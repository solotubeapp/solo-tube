package httpapi

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

type subsBody struct {
	Preview bool          `json:"preview"`
	Cues    []SubtitleCue `json:"cues"`
}

// getSubs fetches subtitles as token ("" = no token) from client IP ip.
func (e *env) getSubs(id, token, ip string) (int, http.Header, subsBody) {
	e.t.Helper()
	req, _ := http.NewRequest("GET", e.srv.URL+"/v1/videos/"+id+"/subtitles?lang=vi", nil)
	if token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	if ip != "" {
		req.Header.Set("CF-Connecting-IP", ip)
	}
	resp, err := http.DefaultClient.Do(req)
	must(e.t, err)
	defer resp.Body.Close()
	var out subsBody
	raw, _ := io.ReadAll(resp.Body)
	if resp.StatusCode == 200 {
		must(e.t, json.Unmarshal(raw, &out))
	}
	return resp.StatusCode, resp.Header, out
}

// A 10-minute track: one cue every 5 seconds.
func (e *env) longTrack(id string) {
	e.t.Helper()
	var en, vi []string
	for i := 1; i <= 120; i++ {
		s := float64(i-1) * 5
		en = append(en, fmt.Sprintf(`{"i":%d,"s":%g,"e":%g,"t":"Line %d."}`, i, s, s+5, i))
		vi = append(vi, fmt.Sprintf(`{"i":%d,"t":"Dòng %d."}`, i, i))
	}
	score := float32(1)
	must(e.t, e.st.SaveTrack(context.Background(), store.Track{VideoID: id, Lang: "en", Kind: "original", Source: "stt", ModelVersion: "t2",
		Cues: json.RawMessage("[" + strings.Join(en, ",") + "]"), CueCount: 120, QAScore: &score, QAIssues: json.RawMessage(`[]`), Status: "published"}))
	must(e.t, e.st.SaveTrack(context.Background(), store.Track{VideoID: id, Lang: "vi", Kind: "translation", Source: "llm", ModelVersion: "t2",
		Cues: json.RawMessage("[" + strings.Join(vi, ",") + "]"), CueCount: 120, QAScore: &score, QAIssues: json.RawMessage(`[]`), Status: "published"}))
}

// The whole translated track needs the app's sign-in (guests included); without a token
// only a cacheable preview is served (final review #34).
func TestSubtitlesNeedSignInForWholeTrack(t *testing.T) {
	e := setup(t)
	e.longTrack("vid00000001")

	code, h, anon := e.getSubs("vid00000001", "", "")
	if code != 200 || !anon.Preview || len(anon.Cues) != 18 || anon.Cues[17].Start >= subtitlePreviewSec {
		t.Fatalf("preview: %d preview=%v cues=%d", code, anon.Preview, len(anon.Cues))
	}
	if anon.Cues[0].TR != "Dòng 1." {
		t.Fatalf("preview not bilingual: %+v", anon.Cues[0])
	}
	if cc := h.Get("Cache-Control"); !strings.HasPrefix(cc, "public") || !strings.Contains(h.Get("Vary"), "Authorization") {
		t.Fatalf("preview headers: %q vary %q", cc, h.Get("Vary"))
	}

	// A guest (anonymous Firebase user) gets everything, privately cacheable.
	code, h, full := e.getSubs("vid00000001", "dev:anon-guest", "")
	if code != 200 || full.Preview || len(full.Cues) != 120 || full.Cues[119].TR != "Dòng 120." {
		t.Fatalf("guest: %d preview=%v cues=%d", code, full.Preview, len(full.Cues))
	}
	if cc := h.Get("Cache-Control"); !strings.HasPrefix(cc, "private") {
		t.Fatalf("full track cache-control %q", cc)
	}
	// A bad token is refused (the app refreshes it) rather than silently downgraded.
	if code, _, _ := e.getSubs("vid00000001", "not-a-token", ""); code != 401 {
		t.Fatalf("bad token: %d", code)
	}
	if code, _, _ := e.getSubs("zzzzzzzzzzz", "dev:anon-guest", ""); code != 404 {
		t.Fatalf("missing: %d", code)
	}
}

func TestSubtitlesDailyVideoCaps(t *testing.T) {
	e := setup(t)
	_, lo, _ := net.ParseCIDR("127.0.0.0/8")
	e.api.Cfg.TrustedProxies = []*net.IPNet{lo}
	e.api.Cfg.SubtitleVideosPerUserDay = 2
	e.api.Cfg.SubtitleVideosPerIPDay = 3

	for _, id := range []string{"vid00000001", "vid00000002", "vid00000001"} {
		if code, _, _ := e.getSubs(id, "dev:scraper", "198.51.100.1"); code != 200 {
			t.Fatalf("%s: %d", id, code)
		}
	}
	code, h, _ := e.getSubs("vid00000003", "dev:scraper", "198.51.100.1")
	if code != 429 || h.Get("Retry-After") == "" {
		t.Fatalf("3rd video for one account: %d", code)
	}
	// Re-reading a video already read today stays allowed.
	if code, _, _ := e.getSubs("vid00000002", "dev:scraper", "198.51.100.1"); code != 200 {
		t.Fatalf("re-read: %d", code)
	}
	// New guest accounts from the same IP share the IP's cap (3 videos).
	if code, _, _ := e.getSubs("vid00000003", "dev:anon-2", "198.51.100.1"); code != 200 {
		t.Fatalf("another account, 3rd video on the IP: %d", code)
	}
	if code, _, _ := e.getSubs("vid00000003", "dev:anon-3", "198.51.100.1"); code != 200 {
		t.Fatalf("known video on the IP: %d", code)
	}
	// A 4th video on the IP is refused for every account; another IP is fine.
	_, err := e.st.UpsertVideoMeta(context.Background(), store.VideoMeta{ID: "vid00000004", ChannelID: "UCtest00000000000000000a", Title: "V4", DurationSec: 300}, "transcribed", "")
	must(t, err)
	e.longTrack("vid00000004")
	if code, _, _ := e.getSubs("vid00000004", "dev:anon-4", "198.51.100.1"); code != 429 {
		t.Fatalf("4th video on one IP: %d", code)
	}
	if code, _, _ := e.getSubs("vid00000004", "dev:anon-4", "198.51.100.2"); code != 200 {
		t.Fatalf("other IP: %d", code)
	}

	// Previews (no token) have their own per-minute limit per IP (retried if the
	// fixed window happens to roll over during the loop).
	for attempt := 0; ; attempt++ {
		minute := time.Now().Unix() / 60
		ip := fmt.Sprintf("198.51.100.%d", 10+attempt)
		for i := range subtitleAnonPerMinute {
			if code, _, _ := e.getSubs("vid00000001", "", ip); code != 200 {
				t.Fatalf("preview %d: %d", i+1, code)
			}
		}
		code, _, _ := e.getSubs("vid00000001", "", ip)
		if time.Now().Unix()/60 != minute && attempt < 2 {
			continue
		}
		if code != 429 {
			t.Fatalf("preview over the limit: %d", code)
		}
		break
	}
}
