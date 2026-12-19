package httpapi

import (
	"context"
	"fmt"
	"net/url"
	"testing"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// The Channels tab pages like the Videos tab.
func TestSearchChannelsPaging(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	for i := range pageSize + 3 {
		id := fmt.Sprintf("UCpage%018d", i)
		must(t, e.st.UpsertChannel(ctx, store.Channel{ID: id, Title: fmt.Sprintf("Giraffe Talk %d", i), SubscriberCount: int64(1000 + i)}))
		addVideo(t, e.st, testVideo{id: fmt.Sprintf("giraf%06d", i), channel: id, title: "A walk", level: 5, pop: 0.2})
	}
	const tok = "dev:chpages"
	code, p1 := e.search(tok, url.Values{"q": {"giraffe"}, "type": {"channels"}})
	if code != 200 || len(p1.Channels) != pageSize || p1.NextCursor == "" {
		t.Fatalf("page 1: %d %d %q", code, len(p1.Channels), p1.NextCursor)
	}
	code, p2 := e.search(tok, url.Values{"q": {"giraffe"}, "type": {"channels"}, "cursor": {p1.NextCursor}})
	if code != 200 || len(p2.Channels) != 3 || p2.NextCursor != "" {
		t.Fatalf("page 2: %d %d %q", code, len(p2.Channels), p2.NextCursor)
	}
	// A topic without words has no channels to show.
	if code, r := e.search(tok, url.Values{"topic": {"2"}, "type": {"channels"}}); code != 200 || len(r.Channels) != 0 || len(r.Videos) != 0 {
		t.Fatalf("channels by topic: %d %+v", code, r)
	}
}

func TestSearchStoreFailures(t *testing.T) {
	e := setup(t)
	const tok = "dev:searchfail"
	e.userID(tok)
	for _, c := range []struct {
		name, table, like string
		skip              int
		q                 url.Values
	}{
		{"channels tab", "channels", "%c.search_doc @@ q.tsq%", 0, url.Values{"q": {"zebra"}, "type": {"channels"}}},
		{"channels on all", "channels", "%c.search_doc @@ q.tsq%", 0, url.Values{"q": {"zebra"}}},
		{"videos", "videos", "%s.meta_doc @@ q.tsq%", 0, url.Values{"q": {"zebra"}}},
		{"any-word fallback", "videos", "%s.meta_doc @@ q.tsq%", 1, url.Values{"q": {"zebra zzqqxx"}}},
		{"cards", "videos", "%unnest($2::text[]) WITH ORDINALITY%", 0, url.Values{"q": {"zebra"}}},
	} {
		t.Run(c.name, func(t *testing.T) {
			defer e.failQueryAfter(c.table, c.like, c.skip)()
			if code, _, b := e.raw("GET", "/v1/search?"+c.q.Encode(), tok, "", nil); code != 500 || errCode(b) != "internal" {
				t.Fatalf("%d %s", code, b)
			}
		})
	}
}
