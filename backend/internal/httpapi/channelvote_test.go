package httpapi

import (
	"context"
	"fmt"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/youtube"
)

// fakeVetter resolves "@<name>" handles to channels; names starting with a verdict
// (vi-, shorts-, kids-) fail vetting, "@missing" does not exist, "@down" errors.
type fakeVetter struct {
	mu    sync.Mutex
	calls int
}

func (f *fakeVetter) VetChannel(_ context.Context, ref string) (youtube.Channel, youtube.Vetting, error) {
	f.mu.Lock()
	f.calls++
	f.mu.Unlock()
	name := strings.TrimPrefix(strings.ToLower(ref), "@")
	switch {
	case name == "missing":
		return youtube.Channel{}, youtube.Vetting{}, fmt.Errorf("%w: %q", youtube.ErrChannelNotFound, ref)
	case name == "down":
		return youtube.Channel{}, youtube.Vetting{}, fmt.Errorf("youtube channels: HTTP 403: quota")
	}
	id := "UC" + strings.Repeat("x", 22-len(name)) + name
	if len(name) > 22 {
		id = "UC" + name[:22]
	}
	ch := youtube.Channel{ID: id, Handle: "@" + name, Title: strings.ToUpper(name[:1]) + name[1:], Subscribers: 1000}
	v := youtube.Vetting{OK: true, Sample: 15}
	switch {
	case strings.HasPrefix(name, "vi-"):
		v = youtube.Vetting{Reason: "not_english"}
	case strings.HasPrefix(name, "shorts-"):
		v = youtube.Vetting{Reason: "shorts_only"}
	case strings.HasPrefix(name, "kids-"):
		v = youtube.Vetting{Reason: "made_for_kids"}
	}
	return ch, v, nil
}

type voteBody struct {
	WeekStart   string                    `json:"week_start"`
	EndsAt      time.Time                 `json:"ends_at"`
	WeeklyLimit int                       `json:"weekly_limit"`
	VotesLeft   int                       `json:"votes_left"`
	TotalVotes  int                       `json:"total_votes"`
	CanVote     bool                      `json:"can_vote"`
	AutoCheck   bool                      `json:"auto_check"`
	Candidates  []store.ChannelSuggestion `json:"candidates"`
	Winners     []store.ChannelSuggestion `json:"winners"`
	Mine        []store.ChannelSuggestion `json:"my_suggestions"`
}

type errBody struct {
	Error struct {
		Code string `json:"code"`
	} `json:"error"`
}

type sugBody struct {
	Suggestion store.ChannelSuggestion `json:"suggestion"`
	Existing   bool                    `json:"existing"`
}

func (e *env) board(t *testing.T, token string) voteBody {
	t.Helper()
	e.rdb.FlushDB(context.Background()) // the board is cached for a few seconds
	var b voteBody
	if code := e.do("GET", "/v1/channel-vote", token, nil, &b); code != 200 {
		t.Fatalf("board: %d", code)
	}
	return b
}

func TestParseChannelRef(t *testing.T) {
	for _, c := range []struct{ in, key, ref, err string }{
		{"https://www.youtube.com/@EasyEnglish", "@easyenglish", "@easyenglish", ""},
		{"youtube.com/@EasyEnglish/videos", "@easyenglish", "@easyenglish", ""},
		{"m.youtube.com/@x.y_z-1", "@x.y_z-1", "@x.y_z-1", ""},
		{"@Slow_News", "@slow_news", "@slow_news", ""},
		{"slownews", "@slownews", "@slownews", ""},
		{"UCabcdefghijklmnopqrstuv", "id:UCabcdefghijklmnopqrstuv", "UCabcdefghijklmnopqrstuv", ""},
		{"https://youtube.com/channel/UCabcdefghijklmnopqrstuv/featured", "id:UCabcdefghijklmnopqrstuv", "UCabcdefghijklmnopqrstuv", ""},
		{"https://www.youtube.com/c/OfficeTalk", "url:c/officetalk", "", ""},
		{"https://www.youtube.com/user/OldName", "url:user/oldname", "", ""},
		{"https://youtu.be/dQw4w9WgXcQ", "", "", "video"},
		{"https://www.youtube.com/watch?v=dQw4w9WgXcQ", "", "", "video"},
		{"https://www.youtube.com/shorts/abc", "", "", "video"},
		{"https://vimeo.com/@someone", "", "", "bad"},
		{"two words", "", "", "bad"},
		{"", "", "", "bad"},
		{"https://youtube.com/channel/notanid", "", "", "bad"},
	} {
		key, ref, err := parseChannelRef(c.in)
		switch {
		case c.err == "video" && err != errVideoLink, c.err == "bad" && (err == nil || err == errVideoLink), c.err == "" && err != nil:
			t.Errorf("%q: err %v", c.in, err)
		case c.err == "" && (key != c.key || ref != c.ref):
			t.Errorf("%q: got %q %q", c.in, key, ref)
		}
	}
}

func TestVoteWeekBoundaries(t *testing.T) {
	ict := time.FixedZone("ICT", 7*3600)
	for _, c := range []struct {
		at   time.Time
		want string
	}{
		{time.Date(2026, 12, 20, 23, 59, 59, 0, ict), "2026-12-14"},                         // Sunday night
		{time.Date(2026, 12, 21, 0, 0, 0, 0, ict), "2026-12-21"},                            // Monday 00:00
		{time.Date(2026, 12, 20, 17, 0, 0, 0, time.UTC), "2026-12-21"},                      // = Monday 00:00 ICT
		{time.Date(2026, 12, 20, 16, 59, 59, 0, time.UTC), "2026-12-14"},                    // = Sunday 23:59:59 ICT
		{time.Date(2027, 1, 1, 10, 0, 0, 0, ict), "2026-12-28"},                             // across a year
		{time.Date(2026, 12, 14, 0, 0, 0, 0, ict), "2026-12-14"},                            // Monday itself
		{time.Date(2026, 12, 16, 12, 0, 0, 0, time.FixedZone("X", -10*3600)), "2026-12-14"}, // = Thu 05:00 ICT
	} {
		if got := store.VoteWeek(c.at).Format(time.DateOnly); got != c.want {
			t.Errorf("%s: got %s, want %s", c.at, got, c.want)
		}
	}
}

func TestChannelVoteGuestsAndReview(t *testing.T) {
	e := setup(t)
	const guest, alice = "dev:anon-g1", "dev:alice"
	b := e.board(t, guest)
	if b.CanVote || b.AutoCheck || b.WeeklyLimit != 3 || b.VotesLeft != 3 || len(b.Candidates) != 0 {
		t.Fatalf("guest board: %+v", b)
	}
	if !strings.HasPrefix(b.EndsAt.Format(time.RFC3339), b.EndsAt.Format("2006-01-02")+"T00:00:00+07:00") || b.EndsAt.Weekday() != time.Monday {
		t.Fatalf("ends_at: %s", b.EndsAt)
	}
	var eb errBody
	if code := e.do("POST", "/v1/channel-vote/suggestions", guest, map[string]string{"input": "@someone"}, &eb); code != 403 || eb.Error.Code != "sign_in_required" {
		t.Fatalf("guest suggest: %d %+v", code, eb)
	}
	if code := e.do("PUT", "/v1/channel-vote/suggestions/1/vote", guest, nil, &eb); code != 403 {
		t.Fatalf("guest vote: %d", code)
	}

	// Without a YouTube key, a suggestion waits for review and is not on the board.
	var sb sugBody
	if code := e.do("POST", "/v1/channel-vote/suggestions", alice, map[string]string{"input": "youtube.com/@EasyEnglish"}, &sb); code != 202 ||
		sb.Suggestion.Status != "pending_review" || sb.Suggestion.Handle != "@easyenglish" {
		t.Fatalf("pending: %d %+v", code, sb)
	}
	if code := e.do("POST", "/v1/channel-vote/suggestions", "dev:bob", map[string]string{"input": "@easyenglish"}, &sb); code != 200 || !sb.Existing {
		t.Fatalf("duplicate: %d %+v", code, sb)
	}
	b = e.board(t, alice)
	if !b.CanVote || len(b.Candidates) != 0 || len(b.Mine) != 1 || b.Mine[0].Status != "pending_review" {
		t.Fatalf("alice board: %+v", b)
	}
	if code := e.do("POST", "/v1/channel-vote/suggestions", alice, map[string]string{"input": "https://youtu.be/dQw4w9WgXcQ"}, &eb); code != 422 || eb.Error.Code != "video_link" {
		t.Fatalf("video link: %d %+v", code, eb)
	}
	if code := e.do("POST", "/v1/channel-vote/suggestions", alice, map[string]string{"input": "not a link"}, &eb); code != 422 || eb.Error.Code != "bad_link" {
		t.Fatalf("bad link: %d %+v", code, eb)
	}
	// Already in the catalog (by handle or id).
	h := "@InCatalog"
	must(t, e.st.UpsertChannel(context.Background(), store.Channel{ID: "UCincatalog0000000000000", Handle: &h, Title: "In catalog"}))
	for _, in := range []string{"@incatalog", "UCincatalog0000000000000"} {
		if code := e.do("POST", "/v1/channel-vote/suggestions", alice, map[string]string{"input": in}, &eb); code != 409 || eb.Error.Code != "already_added" {
			t.Fatalf("in catalog %s: %d %+v", in, code, eb)
		}
	}

	// An admin opens it for votes.
	must(t, e.st.ApproveChannelSuggestion(context.Background(), sb.Suggestion.ID, store.ResolvedChannel{
		ChannelID: "UCeasyenglish00000000000", Handle: "@easyenglish", Title: "Easy English Kitchen", LevelLabel: "A2–B1"}))
	b = e.board(t, guest)
	if len(b.Candidates) != 1 || b.Candidates[0].Title != "Easy English Kitchen" || b.Candidates[0].Input != "" {
		t.Fatalf("after approve: %+v", b.Candidates)
	}
}

func TestChannelSuggestWithVetting(t *testing.T) {
	e := setup(t)
	v := &fakeVetter{}
	e.api.Vetter = v
	const alice = "dev:alice"
	var sb sugBody
	if code := e.do("POST", "/v1/channel-vote/suggestions", alice, map[string]string{"input": "https://www.youtube.com/@TechTen"}, &sb); code != 201 ||
		sb.Suggestion.Status != "open" || sb.Suggestion.ChannelID == nil || sb.Suggestion.Title != "Techten" {
		t.Fatalf("vetted: %d %+v", code, sb)
	}
	first := sb.Suggestion.ID
	// The same channel by its id is the same suggestion.
	if code := e.do("POST", "/v1/channel-vote/suggestions", "dev:bob", map[string]string{"input": *sb.Suggestion.ChannelID}, &sb); code != 200 || sb.Suggestion.ID != first || !sb.Existing {
		t.Fatalf("same channel by id: %d %+v", code, sb)
	}
	var eb errBody
	for in, want := range map[string]string{"@vi-kenh": "not_english", "@shorts-only": "shorts_only", "@kids-fun": "made_for_kids", "@missing": "channel_not_found"} {
		if code := e.do("POST", "/v1/channel-vote/suggestions", alice, map[string]string{"input": in}, &eb); code != 422 || eb.Error.Code != want {
			t.Fatalf("%s: %d %+v", in, code, eb)
		}
	}
	// A rejected channel is remembered: no second YouTube lookup.
	calls := v.calls
	if code := e.do("POST", "/v1/channel-vote/suggestions", "dev:carol", map[string]string{"input": "@vi-kenh"}, &eb); code != 422 || eb.Error.Code != "rejected" || v.calls != calls {
		t.Fatalf("remembered rejection: %d %+v calls %d->%d", code, eb, calls, v.calls)
	}
	// YouTube down: kept for review instead of failing.
	if code := e.do("POST", "/v1/channel-vote/suggestions", alice, map[string]string{"input": "@down"}, &sb); code != 202 || sb.Suggestion.Status != "pending_review" {
		t.Fatalf("youtube down: %d %+v", code, sb)
	}
	if b := e.board(t, alice); !b.AutoCheck || len(b.Candidates) != 1 {
		t.Fatalf("board: %+v", b)
	}
}

func openSuggestions(t *testing.T, e *env, names ...string) []int64 {
	t.Helper()
	owner, err := e.st.UpsertUser(context.Background(), store.Identity{FirebaseUID: "dev:owner", Provider: "dev"})
	must(t, err)
	var ids []int64
	for _, n := range names {
		cid := "UC" + strings.Repeat("0", 22-len(n)) + n
		s, created, err := e.st.SuggestChannel(context.Background(), store.NewSuggestion{Ref: "id:" + cid, Input: "@" + n, ChannelID: &cid,
			Handle: "@" + n, Title: n, Status: "open", SuggestedBy: owner})
		must(t, err)
		if !created {
			t.Fatalf("%s not created", n)
		}
		ids = append(ids, s.ID)
	}
	return ids
}

func TestChannelVoteRules(t *testing.T) {
	e := setup(t)
	ids := openSuggestions(t, e, "aaa", "bbb", "ccc", "ddd")
	const alice, bob = "dev:alice", "dev:bob"
	path := func(id int64) string { return fmt.Sprintf("/v1/channel-vote/suggestions/%d/vote", id) }
	var r store.VoteResult
	for i, id := range ids[:3] {
		if code := e.do("PUT", path(id), alice, nil, &r); code != 200 || r.Votes != 1 || r.VotesLeft != 2-i || !r.Voted {
			t.Fatalf("vote %d: %d %+v", i, code, r)
		}
	}
	var eb errBody
	if code := e.do("PUT", path(ids[3]), alice, nil, &eb); code != 409 || eb.Error.Code != "vote_limit" {
		t.Fatalf("4th vote: %d %+v", code, eb)
	}
	// Voting again for the same channel changes nothing.
	if code := e.do("PUT", path(ids[0]), alice, nil, &r); code != 200 || r.Votes != 1 || r.VotesLeft != 0 {
		t.Fatalf("repeat vote: %d %+v", code, r)
	}
	// Unvote gives the vote back; unvoting twice is harmless.
	if code := e.do("DELETE", path(ids[0]), alice, nil, &r); code != 200 || r.Votes != 0 || r.VotesLeft != 1 {
		t.Fatalf("unvote: %d %+v", code, r)
	}
	if code := e.do("DELETE", path(ids[0]), alice, nil, &r); code != 200 || r.VotesLeft != 1 {
		t.Fatalf("unvote twice: %d %+v", code, r)
	}
	if code := e.do("PUT", path(ids[3]), alice, nil, &r); code != 200 || r.VotesLeft != 0 {
		t.Fatalf("vote after unvote: %d %+v", code, r)
	}
	e.do("PUT", path(ids[3]), bob, nil, &r)
	e.do("PUT", path(ids[1]), bob, nil, &r)
	if code := e.do("PUT", path(999999), bob, nil, &eb); code != 404 {
		t.Fatalf("unknown suggestion: %d", code)
	}
	if code := e.do("PUT", "/v1/channel-vote/suggestions/x/vote", bob, nil, &eb); code != 400 {
		t.Fatalf("bad id: %d", code)
	}

	// Board: most voted first, then the rest; the caller's votes are flagged.
	b := e.board(t, alice)
	if b.TotalVotes != 5 || b.VotesLeft != 0 || len(b.Candidates) != 4 {
		t.Fatalf("board: %+v", b)
	}
	got := []string{}
	for _, c := range b.Candidates {
		got = append(got, fmt.Sprintf("%s:%d:%v", c.Title, c.Votes, c.Voted))
	}
	if strings.Join(got, " ") != "bbb:2:true ddd:2:true ccc:1:true aaa:0:false" {
		t.Fatalf("order: %v", got)
	}

	// Next week starts from zero; last week's votes stay where they were.
	ctx := context.Background()
	aliceID, _ := e.st.UpsertUser(ctx, store.Identity{FirebaseUID: "dev:alice", Provider: "dev"})
	next := store.VoteWeek(time.Now()).AddDate(0, 0, 7)
	r2, err := e.st.VoteChannel(ctx, next, aliceID, ids[0], store.VoteWeeklyLimit)
	if err != nil || r2.Votes != 1 || r2.VotesLeft != 2 {
		t.Fatalf("next week: %+v %v", r2, err)
	}
	nb, err := e.st.ChannelVoteBoard(ctx, next, 20)
	if err != nil || nb.TotalVotes != 1 || nb.Candidates[0].ID != ids[0] {
		t.Fatalf("next week board: %+v %v", nb, err)
	}

	// The winner closes for votes and is listed under winners.
	top, err := e.st.TopChannelSuggestion(ctx, time.Now())
	if err != nil || top.ID != ids[1] || top.Votes != 2 { // bbb ties ddd and was suggested first
		t.Fatalf("top: %+v %v", top, err)
	}
	if _, err := e.st.MarkChannelVoteWinner(ctx, top.ID, time.Now()); err != nil {
		t.Fatal(err)
	}
	if _, err := e.st.MarkChannelVoteWinner(ctx, top.ID, time.Now()); err == nil {
		t.Fatal("marked twice")
	}
	if code := e.do("PUT", path(top.ID), "dev:carol", nil, &eb); code != 409 || eb.Error.Code != "closed" {
		t.Fatalf("vote for a winner: %d %+v", code, eb)
	}
	b = e.board(t, "dev:carol")
	if len(b.Winners) != 1 || b.Winners[0].ID != top.ID || b.Winners[0].WonWeek == nil {
		t.Fatalf("winners: %+v", b.Winners)
	}
	for _, c := range b.Candidates {
		if c.ID == top.ID {
			t.Fatal("winner still a candidate")
		}
	}
	// A suggestion without a channel id cannot win.
	pending, _, err := e.st.SuggestChannel(ctx, store.NewSuggestion{Ref: "@raw", Input: "@raw", Status: "pending_review", SuggestedBy: aliceID})
	must(t, err)
	if _, err := e.st.MarkChannelVoteWinner(ctx, pending.ID, time.Now()); err == nil {
		t.Fatal("pending suggestion won")
	}
	must(t, e.st.RejectChannelSuggestion(ctx, pending.ID, "Not a learning channel"))
	if b := e.board(t, alice); len(b.Mine) == 0 || b.Mine[0].Status != "rejected" || b.Mine[0].StatusReason != "Not a learning channel" {
		t.Fatalf("my rejected suggestion: %+v", b.Mine)
	}
}

// Many concurrent votes from one learner: exactly 3 count. Many learners voting for
// one channel at once: every vote counts.
func TestChannelVoteConcurrency(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	ids := openSuggestions(t, e, "c1", "c2", "c3", "c4", "c5", "c6", "c7", "c8")
	week := store.VoteWeek(time.Now())
	alice, err := e.st.UpsertUser(ctx, store.Identity{FirebaseUID: "dev:alice", Provider: "dev"})
	must(t, err)

	var wg sync.WaitGroup
	var mu sync.Mutex
	ok, limited := 0, 0
	for i := range 24 {
		wg.Add(1)
		go func(id int64) {
			defer wg.Done()
			_, err := e.st.VoteChannel(ctx, week, alice, id, store.VoteWeeklyLimit)
			mu.Lock()
			defer mu.Unlock()
			switch {
			case err == nil:
				ok++
			case err == store.ErrVoteLimit:
				limited++
			default:
				t.Error(err)
			}
		}(ids[i%7]) // c8 is kept for the second part
	}
	wg.Wait()
	mine, used, err := e.st.MyChannelVotes(ctx, week, alice)
	must(t, err)
	if len(mine) != 3 || used != 3 {
		t.Fatalf("one learner: %d votes, quota %d (ok %d, limited %d)", len(mine), used, ok, limited)
	}
	b, err := e.st.ChannelVoteBoard(ctx, week, 20)
	must(t, err)
	if b.TotalVotes != 3 {
		t.Fatalf("tallies: %d", b.TotalVotes)
	}

	const voters = 40
	users := make([]uuid.UUID, voters)
	for i := range users {
		users[i], err = e.st.UpsertUser(ctx, store.Identity{FirebaseUID: fmt.Sprintf("dev:u%d", i), Provider: "dev"})
		must(t, err)
	}
	for _, u := range users {
		wg.Add(2)
		for range 2 { // each learner double-taps
			go func(u uuid.UUID) {
				defer wg.Done()
				if _, err := e.st.VoteChannel(ctx, week, u, ids[7], store.VoteWeeklyLimit); err != nil {
					t.Error(err)
				}
			}(u)
		}
	}
	wg.Wait()
	top, err := e.st.TopChannelSuggestion(ctx, week)
	must(t, err)
	if top.ID != ids[7] || top.Votes != voters {
		t.Fatalf("hot channel: %+v", top)
	}
	// Concurrent unvotes never go below zero or give back more than was used.
	for _, u := range users[:10] {
		wg.Add(2)
		for range 2 {
			go func(u uuid.UUID) {
				defer wg.Done()
				if _, err := e.st.UnvoteChannel(ctx, week, u, ids[7], store.VoteWeeklyLimit); err != nil {
					t.Error(err)
				}
			}(u)
		}
	}
	wg.Wait()
	top, _ = e.st.TopChannelSuggestion(ctx, week)
	_, used, _ = e.st.MyChannelVotes(ctx, week, users[0])
	if top.Votes != voters-10 || used != 0 {
		t.Fatalf("after unvotes: votes %d, quota %d", top.Votes, used)
	}
}

func TestVideoUnavailableReport(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	_, err := e.st.Pool.Exec(ctx, `UPDATE videos SET metadata_refreshed_at = now() - interval '2 hours'`)
	must(t, err)
	var r struct {
		Queued bool `json:"recheck_queued"`
	}
	if code := e.do("POST", "/v1/videos/vid00000002/unavailable", "dev:anon-g", map[string]string{"reason": "embed_disabled"}, &r); code != 202 || !r.Queued {
		t.Fatalf("report: %d %+v", code, r)
	}
	// Rechecked first by the metadata refresh.
	ids, err := e.st.StaleVideoIDs(ctx, time.Now(), 24*time.Hour, 1)
	if err != nil || len(ids) != 1 || ids[0] != "vid00000002" {
		t.Fatalf("stale ids: %v %v", ids, err)
	}
	if code := e.do("POST", "/v1/videos/vid00000002/unavailable", "dev:bob", map[string]string{"reason": "removed"}, &r); code != 202 || r.Queued {
		t.Fatalf("second report: %d %+v", code, r)
	}
	if n, _ := e.st.VideoUnavailableReports(ctx, "vid00000002"); n != 2 {
		t.Fatalf("reports: %d", n)
	}
	// A video refreshed moments ago is not queued again.
	if code := e.do("POST", "/v1/videos/vid00000001/unavailable", "dev:bob", map[string]string{"reason": "removed"}, &r); code != 202 || !r.Queued {
		t.Fatalf("other video: %d %+v", code, r)
	}
	_, err = e.st.Pool.Exec(ctx, `UPDATE videos SET metadata_refreshed_at = now() WHERE id = 'vid00000003'`)
	must(t, err)
	if code := e.do("POST", "/v1/videos/vid00000003/unavailable", "dev:bob", map[string]string{"reason": "region"}, &r); code != 202 || r.Queued {
		t.Fatalf("fresh video: %d %+v", code, r)
	}
	if code := e.do("POST", "/v1/videos/vid00000003/unavailable", "dev:bob", map[string]string{"reason": "boom"}, nil); code != 400 {
		t.Fatalf("bad reason: %d", code)
	}
	if code := e.do("POST", "/v1/videos/zzzzzzzzzzz/unavailable", "dev:bob", map[string]string{"reason": "removed"}, nil); code != 404 {
		t.Fatalf("unknown video: %d", code)
	}
}
