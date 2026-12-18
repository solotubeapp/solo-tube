package notify

import (
	"encoding/xml"
	"fmt"
	"io"
	"regexp"
	"strings"
	"time"
)

// Entry is one video announced by a YouTube channel feed (WebSub payload or RSS).
type Entry struct {
	VideoID   string
	ChannelID string
	Title     string
	Published time.Time
	Updated   time.Time
	Short     bool // the feed links it as a Short (youtube.com/shorts/...)
}

// Feed is a parsed YouTube Atom document.
type Feed struct {
	ChannelID string
	Entries   []Entry
	Deleted   []string // video ids of at:deleted-entry tombstones
}

var (
	reVideoID   = regexp.MustCompile(`^[A-Za-z0-9_-]{11}$`)
	reChannelID = regexp.MustCompile(`^UC[A-Za-z0-9_-]{22}$`)
)

type atomFeed struct {
	XMLName   xml.Name `xml:"http://www.w3.org/2005/Atom feed"`
	ChannelID string   `xml:"http://www.youtube.com/xml/schemas/2015 channelId"`
	Entries   []struct {
		VideoID   string `xml:"http://www.youtube.com/xml/schemas/2015 videoId"`
		ChannelID string `xml:"http://www.youtube.com/xml/schemas/2015 channelId"`
		Title     string `xml:"http://www.w3.org/2005/Atom title"`
		Published string `xml:"http://www.w3.org/2005/Atom published"`
		Updated   string `xml:"http://www.w3.org/2005/Atom updated"`
		Links     []struct {
			Rel  string `xml:"rel,attr"`
			Href string `xml:"href,attr"`
		} `xml:"http://www.w3.org/2005/Atom link"`
	} `xml:"http://www.w3.org/2005/Atom entry"`
	Deleted []struct {
		Ref string `xml:"ref,attr"`
	} `xml:"http://purl.org/atompub/tombstones/1.0 deleted-entry"`
}

// maxFeedBytes bounds what we read from a hub or feed (a real feed is ~20 KB).
const maxFeedBytes = 1 << 20

// ParseFeed decodes a YouTube Atom feed. Entries with malformed ids are dropped, so
// callers can trust VideoID and ChannelID.
func ParseFeed(r io.Reader) (Feed, error) {
	var a atomFeed
	dec := xml.NewDecoder(io.LimitReader(r, maxFeedBytes))
	dec.Strict = true
	if err := dec.Decode(&a); err != nil {
		return Feed{}, fmt.Errorf("parse feed: %w", err)
	}
	f := Feed{}
	if reChannelID.MatchString(strings.TrimSpace(a.ChannelID)) {
		f.ChannelID = strings.TrimSpace(a.ChannelID)
	}
	for _, e := range a.Entries {
		vid, ch := strings.TrimSpace(e.VideoID), strings.TrimSpace(e.ChannelID)
		if ch == "" {
			ch = f.ChannelID
		}
		if !reVideoID.MatchString(vid) || !reChannelID.MatchString(ch) {
			continue
		}
		en := Entry{VideoID: vid, ChannelID: ch, Title: strings.TrimSpace(e.Title), Published: parseTime(e.Published), Updated: parseTime(e.Updated)}
		for _, l := range e.Links {
			if l.Rel == "alternate" && strings.Contains(l.Href, "/shorts/") {
				en.Short = true
			}
		}
		f.Entries = append(f.Entries, en)
	}
	for _, d := range a.Deleted {
		if id, ok := strings.CutPrefix(d.Ref, "yt:video:"); ok && reVideoID.MatchString(id) {
			f.Deleted = append(f.Deleted, id)
		}
	}
	return f, nil
}

func parseTime(s string) time.Time {
	t, err := time.Parse(time.RFC3339Nano, strings.TrimSpace(s))
	if err != nil {
		return time.Time{}
	}
	return t
}
