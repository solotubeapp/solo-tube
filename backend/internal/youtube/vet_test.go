package youtube

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

func TestVet(t *testing.T) {
	long := func(lang string) Video { return Video{Duration: 9 * time.Minute, AudioLanguage: lang} }
	short := Video{Duration: 40 * time.Second, AudioLanguage: "en"}
	for _, c := range []struct {
		name   string
		ch     Channel
		vids   []Video
		ok     bool
		reason string
	}{
		{"english long-form", Channel{}, []Video{long("en"), long("en-US"), short}, true, ""},
		{"undeclared language passes", Channel{}, []Video{long(""), long("")}, true, ""},
		{"shorts only", Channel{}, []Video{short, short, short, long("en")}, false, "shorts_only"},
		{"not english", Channel{}, []Video{long("vi"), long("vi"), long("en")}, false, "not_english"},
		{"mostly english", Channel{}, []Video{long("en"), long("en"), long("en"), long("fr")}, true, ""},
		{"made for kids", Channel{MadeForKids: true}, []Video{long("en"), long("en")}, false, "made_for_kids"},
		{"no uploads", Channel{}, nil, false, "no_videos"},
		{"live streams are not long-form", Channel{}, []Video{{Duration: time.Hour, LiveContent: "live"}, long("en")}, false, "shorts_only"},
	} {
		v := Vet(c.ch, c.vids)
		if v.OK != c.ok || v.Reason != c.reason {
			t.Errorf("%s: got %+v", c.name, v)
		}
	}
}

func TestBlockedIn(t *testing.T) {
	if (Video{}).BlockedIn("VN") {
		t.Error("no restriction")
	}
	if !(Video{RegionBlocked: []string{"DE", "VN"}}).BlockedIn("VN") {
		t.Error("blocked list")
	}
	if !(Video{RegionAllowed: []string{"US"}}).BlockedIn("VN") || (Video{RegionAllowed: []string{"US", "VN"}}).BlockedIn("VN") {
		t.Error("allowed list")
	}
	if ok, reason := Eligibility(Video{Duration: 5 * time.Minute, Embeddable: true, RegionBlocked: []string{"VN"}}, time.Hour); ok || reason != "blocked in Vietnam" {
		t.Errorf("eligibility: %v %q", ok, reason)
	}
}

func TestVetChannelCallsAPI(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("X-Goog-Api-Key") != "k" {
			t.Error("missing key header")
		}
		var body any
		switch r.URL.Path {
		case "/channels":
			if r.URL.Query().Get("forHandle") == "@missing" {
				body = map[string]any{"items": []any{}}
				break
			}
			body = map[string]any{"items": []any{map[string]any{"id": "UCabcdefghijklmnopqrstuv",
				"snippet":        map[string]any{"title": "Easy English", "customUrl": "@easyenglish"},
				"contentDetails": map[string]any{"relatedPlaylists": map[string]any{"uploads": "UUabc"}}}}}
		case "/playlistItems":
			body = map[string]any{"items": []any{
				map[string]any{"contentDetails": map[string]any{"videoId": "v1"}},
				map[string]any{"contentDetails": map[string]any{"videoId": "v2"}}}}
		case "/videos":
			body = map[string]any{"items": []any{
				map[string]any{"id": "v1", "snippet": map[string]any{"defaultAudioLanguage": "en"}, "contentDetails": map[string]any{"duration": "PT8M"}},
				map[string]any{"id": "v2", "snippet": map[string]any{"defaultAudioLanguage": "en"}, "contentDetails": map[string]any{"duration": "PT12M",
					"regionRestriction": map[string]any{"blocked": []string{"VN"}}}}}}
		default:
			t.Errorf("unexpected path %s", r.URL.Path)
		}
		_ = json.NewEncoder(w).Encode(body)
	}))
	defer srv.Close()
	c := &Client{Key: "k", BaseURL: srv.URL, HTTP: srv.Client()}
	ch, v, err := c.VetChannel(context.Background(), "https://www.youtube.com/@easyenglish")
	if err != nil || ch.ID != "UCabcdefghijklmnopqrstuv" || !v.OK || v.Sample != 2 {
		t.Fatalf("vet: %+v %+v %v", ch, v, err)
	}
	vids, _ := c.Videos(context.Background(), []string{"v1", "v2"})
	if len(vids) != 2 || vids[0].BlockedIn("VN") || !vids[1].BlockedIn("VN") {
		t.Fatalf("region restriction: %+v", vids)
	}
	if _, _, err := c.VetChannel(context.Background(), "@missing"); !errors.Is(err, ErrChannelNotFound) {
		t.Fatalf("missing channel: %v", err)
	}
}
