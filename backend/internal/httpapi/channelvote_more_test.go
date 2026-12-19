package httpapi

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
	"testing"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/youtube"
)

// hookVetter runs before() while "YouTube" is being asked, so a test can change the
// database between the handler's reads.
type hookVetter struct {
	fakeVetter
	before func()
}

func (h *hookVetter) VetChannel(ctx context.Context, ref string) (youtube.Channel, youtube.Vetting, error) {
	if h.before != nil {
		h.before()
	}
	return h.fakeVetter.VetChannel(ctx, ref)
}

// vetterID is the channel id fakeVetter gives a handle.
func vetterID(name string) string { return "UC" + strings.Repeat("x", 22-len(name)) + name }

func TestParseChannelRefRejects(t *testing.T) {
	for _, in := range []string{"youtube.com/@bad!handle", "https://www.youtube.com/feed/trending", "%zz", "youtube.com/", "youtube.com/%zz"} {
		if _, _, err := parseChannelRef(in); err == nil || err == errVideoLink {
			t.Errorf("%q: %v", in, err)
		}
	}
}

// The shared board is cached: a learner's own fresh vote still shows on it.
func TestChannelVoteBoardCache(t *testing.T) {
	e := setup(t)
	const alice = "dev:alice"
	e.board(t, alice) // flushes, then caches an empty board
	ids := openSuggestions(t, e, "late")
	var b voteBody
	if code := e.do("GET", "/v1/channel-vote", alice, nil, &b); code != 200 || len(b.Candidates) != 0 {
		t.Fatalf("cached board: %d %+v", code, b)
	}
	if code := e.do("PUT", fmt.Sprintf("/v1/channel-vote/suggestions/%d/vote", ids[0]), alice, nil, nil); code != 200 {
		t.Fatalf("vote: %d", code)
	}
	// The cached board does not know the candidate; the learner's own vote adds it.
	if code := e.do("GET", "/v1/channel-vote", alice, nil, &b); code != 200 || len(b.Candidates) != 1 || b.Candidates[0].ID != ids[0] ||
		!b.Candidates[0].Voted || b.Candidates[0].Votes != 1 || b.Candidates[0].Input != "" || b.VotesLeft != store.VoteWeeklyLimit-1 {
		t.Fatalf("own vote on cached board: %+v", b)
	}
	// A vote for a suggestion that has since closed is not a candidate.
	e.exec(`UPDATE channel_suggestions SET status = 'rejected'`)
	if code := e.do("GET", "/v1/channel-vote", alice, nil, &b); code != 200 || len(b.Candidates) != 0 {
		t.Fatalf("closed vote: %+v", b)
	}
}

func TestChannelVoteStoreFailures(t *testing.T) {
	e := setup(t)
	const alice = "dev:alice"
	get := func() (int, string) {
		code, _, b := e.raw("GET", "/v1/channel-vote", alice, "", nil)
		return code, errCode(b)
	}
	// Winners unreadable (the board itself is fine).
	e.rdb.FlushDB(context.Background())
	e.exec(`ALTER TABLE channel_suggestions RENAME COLUMN decided_at TO decided_gone`)
	if code, c := get(); code != 500 || c != "internal" {
		t.Fatalf("winners: %d %s", code, c)
	}
	e.exec(`ALTER TABLE channel_suggestions RENAME COLUMN decided_gone TO decided_at`)

	// With the board cached, the learner's own reads still fail loudly.
	e.board(t, alice)
	e.exec(`ALTER TABLE channel_votes RENAME TO channel_votes_gone`)
	if code, c := get(); code != 500 || c != "internal" {
		t.Fatalf("my votes: %d %s", code, c)
	}
	e.exec(`ALTER TABLE channel_votes_gone RENAME TO channel_votes`)
	e.exec(`ALTER TABLE channel_suggestions RENAME COLUMN suggested_by TO suggested_gone`)
	if code, c := get(); code != 500 || c != "internal" {
		t.Fatalf("my suggestions: %d %s", code, c)
	}
	e.exec(`ALTER TABLE channel_suggestions RENAME COLUMN suggested_gone TO suggested_by`)
	if code, _ := get(); code != 200 {
		t.Fatalf("restored: %d", code)
	}
}

func TestChannelSuggestionExisting(t *testing.T) {
	e := setup(t)
	const alice = "dev:alice"
	post := func(in string) (int, sugBody, string) {
		var sb sugBody
		code, _, raw := e.raw("POST", "/v1/channel-vote/suggestions", alice, fmt.Sprintf(`{"input":%q}`, in), nil)
		_ = json.Unmarshal(raw, &sb)
		return code, sb, errCode(raw)
	}
	if code, _, b := e.raw("POST", "/v1/channel-vote/suggestions", alice, `{"input":`, nil); code != 400 || errCode(b) != "bad_request" {
		t.Fatalf("malformed: %d %s", code, b)
	}

	// An admin resolved "@resolved" to a channel: suggesting that channel by its id
	// finds it through the channel id (the insert conflicts), not the ref.
	owner, err := e.st.UpsertUser(context.Background(), store.Identity{FirebaseUID: "dev:owner", Provider: "dev"})
	must(t, err)
	cid := "UCresolved00000000000000"
	e.exec(`INSERT INTO channel_suggestions (ref, input, channel_id, handle, title, status, suggested_by)
		VALUES ('@resolved', '@resolved', $1, '@resolved', 'Resolved', 'open', $2)`, cid, owner)
	if code, sb, _ := post(cid); code != 200 || !sb.Existing || sb.Suggestion.Title != "Resolved" || sb.Suggestion.Input != "" {
		t.Fatalf("by channel id: %d %+v", code, sb)
	}

	// A channel that won is already on Solo Tube; one rejected for a reason the app
	// has no text for gets the general message.
	e.exec(`INSERT INTO channel_suggestions (ref, input, status, suggested_by) VALUES ('@winner', '@winner', 'won', $1)`, owner)
	if code, _, c := post("@winner"); code != 409 || c != "already_added" {
		t.Fatalf("won: %d %s", code, c)
	}
	e.exec(`INSERT INTO channel_suggestions (ref, input, status, status_reason, suggested_by) VALUES ('@odd', '@odd', 'rejected', 'spam', $1)`, owner)
	var eb struct {
		Error struct{ Code, Message string } `json:"error"`
	}
	if code := e.do("POST", "/v1/channel-vote/suggestions", alice, map[string]string{"input": "@odd"}, &eb); code != 422 || eb.Error.Code != "rejected" ||
		eb.Error.Message != "This channel can't be added to Solo Tube." {
		t.Fatalf("rejected default: %d %+v", code, eb)
	}

	// With the vetter: "@twin" resolves to a channel another suggestion already holds.
	e.api.Vetter = &hookVetter{}
	twin := vetterID("twin")
	e.exec(`INSERT INTO channel_suggestions (ref, input, channel_id, title, status, suggested_by) VALUES ('url:c/twin', 'x', $1, 'Twin', 'open', $2)`, twin, owner)
	if code, sb, _ := post("@twin"); code != 200 || !sb.Existing || sb.Suggestion.Title != "Twin" {
		t.Fatalf("vetted twin: %d %+v", code, sb)
	}
}

// Store failures while a suggestion is checked and saved answer 500.
func TestChannelSuggestionStoreFailures(t *testing.T) {
	e := setup(t)
	const alice = "dev:alice"
	post := func(in string) (int, string) {
		code, _, b := e.raw("POST", "/v1/channel-vote/suggestions", alice, fmt.Sprintf(`{"input":%q}`, in), nil)
		return code, errCode(b)
	}

	// The suggestions table vanishes while YouTube is asked.
	v := &hookVetter{}
	e.api.Vetter = v
	v.before = func() { e.exec(`ALTER TABLE channel_suggestions RENAME TO channel_suggestions_gone`) }
	if code, c := post("@vanish"); code != 500 || c != "internal" {
		t.Fatalf("find after vetting: %d %s", code, c)
	}
	e.exec(`ALTER TABLE channel_suggestions_gone RENAME TO channel_suggestions`)

	// The catalog cannot be read.
	v.before = func() { e.exec(`ALTER TABLE channels RENAME TO channels_gone`) }
	if code, c := post("@nocatalog"); code != 500 || c != "internal" {
		t.Fatalf("catalog: %d %s", code, c)
	}
	e.exec(`ALTER TABLE channels_gone RENAME TO channels`)

	// The insert itself fails.
	e.api.Vetter = nil
	e.exec(`ALTER TABLE channel_suggestions ADD CONSTRAINT no_boom CHECK (handle <> '@boom') NOT VALID`)
	if code, c := post("@boom"); code != 500 || c != "internal" {
		t.Fatalf("insert: %d %s", code, c)
	}
}

func TestVideoUnavailableBadRequests(t *testing.T) {
	e := setup(t)
	if code, _, b := e.raw("POST", "/v1/videos/bad/unavailable", "dev:x", `{"reason":"removed"}`, nil); code != 400 || errCode(b) != "bad_video_id" {
		t.Fatalf("bad id: %d %s", code, b)
	}
	if code, _, b := e.raw("POST", "/v1/videos/vid00000001/unavailable", "dev:x", `{"reason":`, nil); code != 400 || errCode(b) != "bad_request" {
		t.Fatalf("malformed: %d %s", code, b)
	}
}
