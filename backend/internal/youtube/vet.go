package youtube

import (
	"context"
	"strings"
	"time"
)

// Vetting is the verdict on a suggested channel (Profile > Channel vote).
type Vetting struct {
	OK     bool
	Reason string // not_english | shorts_only | made_for_kids | no_videos
	Sample int    // recent uploads looked at
}

// vetSample is how many recent uploads are checked (2 API units: playlistItems + videos).
const vetSample = 15

// VetChannel resolves a channel reference (id, @handle or link) and checks it fits the
// catalog: English audio, long-form videos (not Shorts only), not made for kids.
func (c *Client) VetChannel(ctx context.Context, ref string) (Channel, Vetting, error) {
	ch, err := c.ResolveChannel(ctx, ref)
	if err != nil {
		return ch, Vetting{}, err
	}
	var vids []Video
	if ch.UploadsPlaylist != "" {
		ids, err := c.UploadIDs(ctx, ch.UploadsPlaylist, vetSample)
		if err != nil {
			return ch, Vetting{}, err
		}
		if vids, err = c.Videos(ctx, ids); err != nil {
			return ch, Vetting{}, err
		}
	}
	return ch, Vet(ch, vids), nil
}

// Vet decides from a channel's recent uploads. A channel needs at least 2 long videos
// (over a minute) among them, and when uploads declare their audio language most must
// be English. Channels whose uploads declare no language pass: an admin reviews the
// winner before it is added.
func Vet(ch Channel, recent []Video) Vetting {
	v := Vetting{Sample: len(recent)}
	if ch.MadeForKids {
		v.Reason = "made_for_kids"
		return v
	}
	if len(recent) == 0 {
		v.Reason = "no_videos"
		return v
	}
	long, declared, english := 0, 0, 0
	for _, x := range recent {
		if x.Duration > 60*time.Second && x.LiveContent != "live" && x.LiveContent != "upcoming" {
			long++
		}
		lang := strings.ToLower(x.AudioLanguage)
		if lang == "" {
			lang = strings.ToLower(x.DefaultLanguage)
		}
		if lang != "" {
			declared++
			if strings.HasPrefix(lang, "en") {
				english++
			}
		}
	}
	switch {
	case declared > 0 && english*10 < declared*6: // under 60% English
		v.Reason = "not_english"
	case long < 2:
		v.Reason = "shorts_only"
	default:
		v.OK = true
	}
	return v
}
