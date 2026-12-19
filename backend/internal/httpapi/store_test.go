package httpapi

import (
	"context"
	"errors"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/dict"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// Same verified email through two sign-in methods (two Firebase uids) is one account,
// never a unique-violation error.
func TestUpsertUserSameEmailTwoProviders(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	a, err := e.st.UpsertUser(ctx, store.Identity{FirebaseUID: "email:1", Email: "an@example.com", Provider: "email"})
	must(t, err)
	b, err := e.st.UpsertUser(ctx, store.Identity{FirebaseUID: "google-uid", Email: "an@example.com", Provider: "google.com"})
	must(t, err)
	if a != b {
		t.Fatalf("same email gave two accounts: %s vs %s", a, b)
	}
	u, err := e.st.GetUser(ctx, a)
	must(t, err)
	if len(u.Providers) != 2 {
		t.Fatalf("providers = %v, want email + google.com", u.Providers)
	}
}

// A ready video stays ready (and visible) while reprocessed; the lease blocks a
// concurrent run; a failed reprocess keeps it ready.
func TestProcessLease(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	status := func() string {
		var s string
		must(t, e.st.Pool.QueryRow(ctx, `SELECT status FROM videos WHERE id = 'vid00000001'`).Scan(&s))
		return s
	}
	ok, wasReady, err := e.st.ClaimForProcessing(ctx, "vid00000001", time.Minute)
	must(t, err)
	if !ok || !wasReady || status() != "ready" {
		t.Fatalf("claim ready video: ok=%v wasReady=%v status=%s", ok, wasReady, status())
	}
	if ok, _, _ := e.st.ClaimForProcessing(ctx, "vid00000001", time.Minute); ok {
		t.Fatal("second claim succeeded while the lease is held")
	}
	must(t, e.st.MarkProcessFailed(ctx, "vid00000001", "boom"))
	if status() != "ready" {
		t.Fatalf("failed reprocess changed status to %s", status())
	}
	if ok, _, _ := e.st.ClaimForProcessing(ctx, "vid00000001", time.Minute); !ok {
		t.Fatal("claim after release failed")
	}
	// Publishing replaces tracks and status atomically.
	score := float32(1)
	tr := store.Track{VideoID: "vid00000001", Lang: "en", Kind: "original", Source: "stt", ModelVersion: "t2",
		Cues: []byte(`[{"i":1,"s":0,"e":2,"t":"New."}]`), CueCount: 1, QAScore: &score, Status: "published"}
	must(t, e.st.PublishProcessed(ctx, "vid00000001", []store.Track{tr},
		store.VideoAnalysis{Level: 6, CEFR: "B1", Features: map[string]any{}}, "ready", ""))
	got, err := e.st.GetTrack(ctx, "vid00000001", "en")
	must(t, err)
	if got.ModelVersion != "t2" || got.Status != "published" {
		t.Fatalf("track not replaced: %+v", got)
	}
	if ok, _, _ := e.st.ClaimForProcessing(ctx, "vid00000001", time.Minute); !ok {
		t.Fatal("publish did not release the lease")
	}
}

// New-word generation is capped per user per day.
func TestDictionaryBudget(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	d := &dict.Service{Store: e.st, LLM: noLLM{}, Model: "fake", Redis: e.rdb, UserDailyGen: 1}
	if _, err := d.Lookup(ctx, "zebra", "vi", "u1"); err != nil {
		t.Fatalf("first lookup: %v", err)
	}
	if _, err := d.Lookup(ctx, "zebra", "vi", "u1"); err != nil {
		t.Fatalf("cached lookup must not need budget: %v", err)
	}
	if _, err := d.Lookup(ctx, "quokka", "vi", "u1"); !errors.Is(err, dict.ErrBudget) {
		t.Fatalf("over budget: got %v, want ErrBudget", err)
	}
	if _, err := d.Lookup(ctx, "quokka", "vi", "u2"); err == nil || errors.Is(err, dict.ErrBudget) {
		t.Fatalf("other user: got %v, want not-found (fake LLM only knows zebra)", err)
	}
}
