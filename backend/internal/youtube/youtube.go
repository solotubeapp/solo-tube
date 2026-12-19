// Package youtube is a small client for the YouTube Data API v3 (metadata only).
// Quota: channels.list, playlistItems.list and videos.list cost 1 unit each, and we
// never call search.list (100 units).
package youtube

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"slices"
	"strconv"
	"strings"
	"time"
)

// Client calls the Data API with an API key.
type Client struct {
	Key     string
	BaseURL string
	HTTP    *http.Client
}

// New returns a client.
func New(key string) *Client {
	return &Client{Key: key, BaseURL: "https://www.googleapis.com/youtube/v3", HTTP: &http.Client{Timeout: 30 * time.Second}}
}

// Channel is channel metadata.
type Channel struct {
	ID              string
	Handle          string
	Title           string
	Description     string
	ThumbnailURL    string
	UploadsPlaylist string
	Subscribers     int64
	Videos          int64
	MadeForKids     bool
}

// Video is video metadata.
type Video struct {
	ID              string
	ChannelID       string
	Title           string
	Description     string
	ThumbnailURL    string
	PublishedAt     time.Time
	Duration        time.Duration
	Views           int64
	Likes           int64
	LiveContent     string // none | live | upcoming
	WasLive         bool   // has liveStreamingDetails (saved livestream)
	DefaultLanguage string
	AudioLanguage   string
	MadeForKids     bool
	Embeddable      bool
	PrivacyStatus   string
	// Region restriction (contentDetails.regionRestriction): ISO 3166-1 alpha-2 codes.
	RegionAllowed []string // when set, only these countries can watch
	RegionBlocked []string
}

// BlockedIn reports whether YouTube blocks the video in country (e.g. "VN").
func (v Video) BlockedIn(country string) bool {
	if slices.Contains(v.RegionBlocked, country) {
		return true
	}
	return v.RegionAllowed != nil && !slices.Contains(v.RegionAllowed, country)
}

// ErrChannelNotFound is returned when no channel matches a reference.
var ErrChannelNotFound = errors.New("channel not found")

func (c *Client) get(ctx context.Context, path string, q url.Values, out any) error {
	// The key goes in a header, never the URL: transport errors (*url.Error) print the
	// full URL and would leak it into logs.
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, c.BaseURL+"/"+path+"?"+q.Encode(), nil)
	if err != nil {
		return err
	}
	req.Header.Set("X-Goog-Api-Key", c.Key)
	resp, err := c.HTTP.Do(req)
	if err != nil {
		return fmt.Errorf("youtube %s: %w", path, err)
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 16<<20))
	if err != nil {
		return err
	}
	if resp.StatusCode != http.StatusOK {
		msg := string(body)
		if len(msg) > 300 {
			msg = msg[:300]
		}
		return fmt.Errorf("youtube %s: HTTP %d: %s", path, resp.StatusCode, msg)
	}
	return json.Unmarshal(body, out)
}

type thumbs struct {
	Default  struct{ URL string } `json:"default"`
	Medium   struct{ URL string } `json:"medium"`
	High     struct{ URL string } `json:"high"`
	Standard struct{ URL string } `json:"standard"`
	Maxres   struct{ URL string } `json:"maxres"`
}

// best is the sharpest thumbnail YouTube lists for the video: maxres (1280x720)
// when it exists, else standard (640x480) or high (480x360). Cards are drawn up to
// ~1200 px wide on 3x phones, so high alone looks soft; the app decodes at display
// size, so a large file costs bandwidth once (cached) but no extra memory.
func (t thumbs) best() string {
	for _, u := range []string{t.Maxres.URL, t.Standard.URL, t.High.URL, t.Medium.URL, t.Default.URL} {
		if u != "" {
			return u
		}
	}
	return ""
}

func (t thumbs) small() string {
	for _, u := range []string{t.Medium.URL, t.Default.URL, t.High.URL} {
		if u != "" {
			return u
		}
	}
	return ""
}

var reChannelID = regexp.MustCompile(`^UC[0-9A-Za-z_-]{22}$`)

// ResolveChannel accepts a channel id, @handle, or channel URL and returns its metadata.
func (c *Client) ResolveChannel(ctx context.Context, ref string) (Channel, error) {
	ref = strings.TrimSpace(ref)
	q := url.Values{"part": {"snippet,contentDetails,statistics,status"}}
	switch {
	case reChannelID.MatchString(ref):
		q.Set("id", ref)
	default:
		if u, err := url.Parse(ref); err == nil && u.Host != "" {
			p := strings.Trim(u.Path, "/")
			switch {
			case strings.HasPrefix(p, "channel/"):
				q.Set("id", strings.TrimPrefix(p, "channel/"))
			case strings.HasPrefix(p, "@"):
				q.Set("forHandle", strings.SplitN(p, "/", 2)[0])
			default:
				return Channel{}, fmt.Errorf("unsupported channel url %q", ref)
			}
		} else {
			if !strings.HasPrefix(ref, "@") {
				ref = "@" + ref
			}
			q.Set("forHandle", ref)
		}
	}
	var out struct {
		Items []struct {
			ID      string `json:"id"`
			Snippet struct {
				Title       string `json:"title"`
				Description string `json:"description"`
				CustomURL   string `json:"customUrl"`
				Thumbnails  thumbs `json:"thumbnails"`
			} `json:"snippet"`
			ContentDetails struct {
				RelatedPlaylists struct {
					Uploads string `json:"uploads"`
				} `json:"relatedPlaylists"`
			} `json:"contentDetails"`
			Statistics struct {
				SubscriberCount string `json:"subscriberCount"`
				VideoCount      string `json:"videoCount"`
			} `json:"statistics"`
			Status struct {
				MadeForKids bool `json:"madeForKids"`
			} `json:"status"`
		} `json:"items"`
	}
	if err := c.get(ctx, "channels", q, &out); err != nil {
		return Channel{}, err
	}
	if len(out.Items) == 0 {
		return Channel{}, fmt.Errorf("%w: %q", ErrChannelNotFound, ref)
	}
	it := out.Items[0]
	return Channel{
		ID: it.ID, Handle: it.Snippet.CustomURL, Title: it.Snippet.Title, Description: it.Snippet.Description,
		ThumbnailURL: it.Snippet.Thumbnails.small(), UploadsPlaylist: it.ContentDetails.RelatedPlaylists.Uploads,
		Subscribers: atoi(it.Statistics.SubscriberCount), Videos: atoi(it.Statistics.VideoCount),
		MadeForKids: it.Status.MadeForKids,
	}, nil
}

// UploadIDs pages through a channel's uploads playlist (newest first) and returns up to max video ids.
func (c *Client) UploadIDs(ctx context.Context, playlistID string, max int) ([]string, error) {
	var ids []string
	page := ""
	for len(ids) < max {
		q := url.Values{"part": {"contentDetails"}, "playlistId": {playlistID}, "maxResults": {"50"}}
		if page != "" {
			q.Set("pageToken", page)
		}
		var out struct {
			NextPageToken string `json:"nextPageToken"`
			Items         []struct {
				ContentDetails struct {
					VideoID string `json:"videoId"`
				} `json:"contentDetails"`
			} `json:"items"`
		}
		if err := c.get(ctx, "playlistItems", q, &out); err != nil {
			return ids, err
		}
		for _, it := range out.Items {
			ids = append(ids, it.ContentDetails.VideoID)
		}
		if out.NextPageToken == "" {
			break
		}
		page = out.NextPageToken
	}
	if len(ids) > max {
		ids = ids[:max]
	}
	return ids, nil
}

// Videos fetches details for up to any number of ids (50 per call).
func (c *Client) Videos(ctx context.Context, ids []string) ([]Video, error) {
	var res []Video
	for start := 0; start < len(ids); start += 50 {
		q := url.Values{
			"part": {"snippet,contentDetails,statistics,status,liveStreamingDetails"},
			"id":   {strings.Join(ids[start:min(start+50, len(ids))], ",")},
		}
		var out struct {
			Items []struct {
				ID      string `json:"id"`
				Snippet struct {
					ChannelID            string    `json:"channelId"`
					Title                string    `json:"title"`
					Description          string    `json:"description"`
					PublishedAt          time.Time `json:"publishedAt"`
					Thumbnails           thumbs    `json:"thumbnails"`
					LiveBroadcastContent string    `json:"liveBroadcastContent"`
					DefaultLanguage      string    `json:"defaultLanguage"`
					DefaultAudioLanguage string    `json:"defaultAudioLanguage"`
				} `json:"snippet"`
				ContentDetails struct {
					Duration          string `json:"duration"`
					RegionRestriction *struct {
						Allowed []string `json:"allowed"`
						Blocked []string `json:"blocked"`
					} `json:"regionRestriction"`
				} `json:"contentDetails"`
				Statistics struct {
					ViewCount string `json:"viewCount"`
					LikeCount string `json:"likeCount"`
				} `json:"statistics"`
				Status struct {
					PrivacyStatus string `json:"privacyStatus"`
					Embeddable    bool   `json:"embeddable"`
					MadeForKids   bool   `json:"madeForKids"`
				} `json:"status"`
				LiveStreamingDetails *json.RawMessage `json:"liveStreamingDetails"`
			} `json:"items"`
		}
		if err := c.get(ctx, "videos", q, &out); err != nil {
			return res, err
		}
		for _, it := range out.Items {
			var allowed, blocked []string
			if rr := it.ContentDetails.RegionRestriction; rr != nil {
				allowed, blocked = rr.Allowed, rr.Blocked // "allowed": [] decodes non-nil: blocked everywhere
			}
			res = append(res, Video{
				ID: it.ID, ChannelID: it.Snippet.ChannelID, Title: it.Snippet.Title, Description: it.Snippet.Description,
				ThumbnailURL: it.Snippet.Thumbnails.best(), PublishedAt: it.Snippet.PublishedAt,
				Duration: ParseDuration(it.ContentDetails.Duration), Views: atoi(it.Statistics.ViewCount),
				Likes: atoi(it.Statistics.LikeCount), LiveContent: it.Snippet.LiveBroadcastContent,
				WasLive: it.LiveStreamingDetails != nil, DefaultLanguage: it.Snippet.DefaultLanguage,
				AudioLanguage: it.Snippet.DefaultAudioLanguage, MadeForKids: it.Status.MadeForKids,
				Embeddable: it.Status.Embeddable, PrivacyStatus: it.Status.PrivacyStatus,
				RegionAllowed: allowed, RegionBlocked: blocked,
			})
		}
	}
	return res, nil
}

var reISODur = regexp.MustCompile(`^P(?:(\d+)D)?T?(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?$`)

// ParseDuration parses an ISO 8601 duration such as PT12M48S.
func ParseDuration(s string) time.Duration {
	m := reISODur.FindStringSubmatch(s)
	if m == nil {
		return 0
	}
	n := func(i int) time.Duration { v, _ := strconv.Atoi(m[i]); return time.Duration(v) }
	return n(1)*24*time.Hour + n(2)*time.Hour + n(3)*time.Minute + n(4)*time.Second
}

func atoi(s string) int64 {
	v, _ := strconv.ParseInt(s, 10, 64)
	return v
}

// Eligibility decides whether a video can enter the app (plan: no Shorts, 1 to 40 minutes,
// no live/premiere, embeddable, public, English audio when declared, not made for kids).
func Eligibility(v Video, maxDuration time.Duration) (ok bool, reason string) {
	switch {
	case v.PrivacyStatus != "" && v.PrivacyStatus != "public":
		return false, "not public"
	case !v.Embeddable:
		return false, "not embeddable"
	case v.BlockedIn("VN"):
		return false, "blocked in Vietnam"
	case v.LiveContent == "live" || v.LiveContent == "upcoming":
		return false, "live or upcoming"
	case v.WasLive:
		return false, "saved livestream"
	case v.MadeForKids:
		return false, "made for kids"
	case v.Duration <= 60*time.Second:
		return false, "short (<= 60s)"
	case v.Duration > maxDuration:
		return false, fmt.Sprintf("longer than %s", maxDuration)
	}
	lang := strings.ToLower(v.AudioLanguage)
	if lang == "" {
		lang = strings.ToLower(v.DefaultLanguage)
	}
	if lang != "" && !strings.HasPrefix(lang, "en") {
		return false, "audio language " + lang
	}
	return true, ""
}
