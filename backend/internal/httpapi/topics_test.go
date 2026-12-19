package httpapi

import (
	"context"
	"errors"
	"net/url"
	"slices"
	"testing"

	"github.com/jackc/pgx/v5/pgconn"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// TV Shows (7) is retired (migration 00016): it is not listed, not accepted as a
// filter, dropped from a learner's choice, and the database refuses new rows on it.
func TestRetiredTopicTV(t *testing.T) {
	e := setup(t)
	ctx := context.Background()

	// store.ActiveTopic agrees with the database.
	var active []int16
	rows, err := e.st.Pool.Query(ctx, `SELECT id FROM topics WHERE retired_at IS NULL ORDER BY id`)
	must(t, err)
	for rows.Next() {
		var id int16
		must(t, rows.Scan(&id))
		active = append(active, id)
	}
	rows.Close()
	var want []int16
	for id := int16(-1); id <= store.MaxTopicID+2; id++ {
		if store.ActiveTopic(id) {
			want = append(want, id)
		}
	}
	if !slices.Equal(active, want) || len(active) != 9 || slices.Contains(active, store.RetiredTopicTV) {
		t.Fatalf("active topics: db %v, store.ActiveTopic %v", active, want)
	}
	var maxID int16
	must(t, e.st.Pool.QueryRow(ctx, `SELECT max(id) FROM topics`).Scan(&maxID))
	if maxID != store.MaxTopicID {
		t.Fatalf("max topic id %d, store.MaxTopicID %d", maxID, store.MaxTopicID)
	}

	// GET /v1/topics: 9, in order, no tv.
	var list struct {
		Topics []store.Topic `json:"topics"`
	}
	if code := e.do("GET", "/v1/topics", "", nil, &list); code != 200 || len(list.Topics) != 9 {
		t.Fatalf("topics: %d %+v", code, list)
	}
	for i, tp := range list.Topics {
		if tp.ID == 7 || tp.Slug == "tv" || (i > 0 && tp.ID <= list.Topics[i-1].ID) {
			t.Fatalf("topics list: %+v", list.Topics)
		}
	}

	// Public topic page.
	if code := e.do("GET", "/v1/public/topics/tv", "", nil, nil); code != 404 {
		t.Fatalf("retired topic page: %d", code)
	}
	if _, err := e.st.TopicBySlug(ctx, "tv"); !errors.Is(err, store.ErrNotFound) {
		t.Fatalf("TopicBySlug(tv): %v", err)
	}

	// PATCH /v1/me: a saved tv choice is dropped, the rest is kept.
	const alice = "dev:alice"
	var me struct {
		Topics []int16 `json:"topics"`
	}
	if code := e.do("PATCH", "/v1/me", alice, map[string]any{"level": 5, "topics": []int{7, 2, 3, 9}, "onboarded": true}, &me); code != 200 ||
		!slices.Equal(me.Topics, []int16{2, 3, 9}) {
		t.Fatalf("patch with tv: %d %v", code, me.Topics)
	}
	// Fewer than 3 once tv is dropped; unknown and duplicate ids are still errors.
	for _, topics := range [][]int{{7, 2, 3}, {2, 3, 11}, {0, 2, 3}, {2, 2, 3}, {7, 7, 2, 3}} {
		if code := e.do("PATCH", "/v1/me", alice, map[string]any{"topics": topics}, nil); code != 400 {
			t.Fatalf("topics %v accepted: %d", topics, code)
		}
	}
	if code := e.do("GET", "/v1/me", alice, nil, &me); code != 200 || !slices.Equal(me.Topics, []int16{2, 3, 9}) {
		t.Fatalf("topics changed by refused patches: %v", me.Topics)
	}
	// The store drops a retired id on its own too (callers other than the handler).
	uid := e.userID(alice)
	must(t, e.st.UpdateProfile(ctx, uid, store.ProfileUpdate{Topics: []int16{7, 1, 4, 5}}))
	u, err := e.st.GetUser(ctx, uid)
	must(t, err)
	if !slices.Equal(u.Topics, []int16{1, 4, 5}) {
		t.Fatalf("store kept tv: %v", u.Topics)
	}

	// Search: browsing or filtering by tv is refused like an unknown topic.
	for _, topic := range []string{"7", "11", "0", "x", "70000"} {
		if code, _ := e.search(alice, url.Values{"topic": {topic}}); code != 400 {
			t.Fatalf("search topic=%s: %d", topic, code)
		}
	}
	if code, _ := e.search(alice, url.Values{"topic": {"2"}}); code != 200 {
		t.Fatalf("search topic=2: %d", code)
	}

	// The database refuses new rows on tv, whichever path writes them.
	checkViolation := func(what string, err error) {
		t.Helper()
		var pgErr *pgconn.PgError
		if !errors.As(err, &pgErr) || pgErr.Code != "23514" {
			t.Fatalf("%s: %v", what, err)
		}
	}
	checkViolation("SaveAnalysis", e.st.SaveAnalysis(ctx, "vid00000001", store.VideoAnalysis{Level: 5, CEFR: "B1",
		Features: map[string]any{}, Topics: map[int16]float32{7: 1}, Tags: map[string]float32{}}))
	tv := store.RetiredTopicTV
	checkViolation("UpsertChannel", e.st.UpsertChannel(ctx, store.Channel{ID: "UCtv00000000000000000001", Title: "TV", DefaultTopicID: &tv}))
	// The failed analysis left the video's topics as they were.
	var n int
	must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FROM video_topics WHERE video_id = 'vid00000001' AND topic_id = 2`).Scan(&n))
	if n != 1 {
		t.Fatal("failed SaveAnalysis changed the video's topics")
	}
}
