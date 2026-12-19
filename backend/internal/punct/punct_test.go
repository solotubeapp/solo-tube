package punct

import (
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/solotubeapp/solo-tube/backend/internal/llm"
	"github.com/solotubeapp/solo-tube/backend/internal/segment"
)

type fake struct {
	reply func(prompt string) string
	calls int
}

func (f *fake) Generate(_ context.Context, r llm.Request) (llm.Response, error) {
	f.calls++
	return llm.Response{Text: f.reply(r.Prompt)}, nil
}

func (f *fake) Embed(context.Context, string, []string, int) ([][]float32, error) { return nil, nil }

var bare = "and they're still doing this texture on the back of phones i don't know if you remember the motorola we've known and loved for so long they've done stuff like this before so this is uh"

func TestNeeds(t *testing.T) {
	if Needs([]segment.Segment{{Text: "You know what kind of sucks? Our phone options here in the US."}}) {
		t.Fatal("punctuated text flagged")
	}
	if !Needs([]segment.Segment{{Text: bare}}) {
		t.Fatal("bare run not flagged")
	}
}

func TestRestoreReplacesBareGroup(t *testing.T) {
	want := "And they're still doing this texture on the back of phones. I don't know if you remember the Motorola we've known and loved for so long, they've done stuff like this before. So this is, uh,"
	f := &fake{reply: func(string) string { return want }}
	segs := []segment.Segment{{Text: bare[:60], S: 1, E: 3}, {Text: bare[60:], S: 3, E: 9}}
	got, _, err := Restore(context.Background(), f, "m", segs)
	if err != nil {
		t.Fatal(err)
	}
	if len(got) != 1 || got[0].Text != want || got[0].S != 1 || got[0].E != 9 {
		t.Fatalf("got %+v", got)
	}
}

func TestRestoreKeepsOriginalWhenRewritten(t *testing.T) {
	f := &fake{reply: func(string) string { return "Motorola keeps the textured back it is known for, which is nice to hold." }}
	segs := []segment.Segment{{Text: bare, S: 0, E: 9}}
	got, _, _ := Restore(context.Background(), f, "m", segs)
	if len(got) != 1 || got[0].Text != bare {
		t.Fatalf("changed words accepted: %+v", got)
	}
}

func TestRestoreSkipsPunctuatedGroups(t *testing.T) {
	f := &fake{reply: func(p string) string { return p }}
	segs := []segment.Segment{{Text: "Okay, so Apple's newest laptop is $599. Actually $499 if you have a student discount."}}
	if _, _, err := Restore(context.Background(), f, "m", segs); err != nil || f.calls != 0 {
		t.Fatalf("calls=%d err=%v", f.calls, err)
	}
}

func TestRestoreAcceptsSmallFixes(t *testing.T) {
	text := "there's these new bang and olsen speakers and it's all wrapped in this actually kind of interesting design it has these milled aluminum sides there's a little slight slope halfway up the phone to the camera plateau so it's kind of nice for holding it your finger rests there and uh they're still doing this texture"
	fixed := "There's these new Bang and Olufsen speakers, and it's all wrapped in this actually kind of interesting design. It has these milled aluminum sides. There's a little slight slope halfway up the phone to the camera plateau, so it's kind of nice for holding it. Your finger rests there, and they're still doing this texture."
	f := &fake{reply: func(string) string { return fixed }}
	got, _, _ := Restore(context.Background(), f, "m", []segment.Segment{{Text: text, S: 0, E: 20}})
	if len(got) != 1 || got[0].Text != fixed {
		t.Fatalf("small fixes rejected: %+v", got)
	}
}

func TestGroupsAndWordMatchEdges(t *testing.T) {
	long := strings.Repeat("word ", groupWords)
	g := groups([]segment.Segment{{Text: long}, {Text: "tail"}, {Text: long}})
	if len(g) != 2 || len(g[0]) != 1 || len(g[1]) != 2 {
		t.Fatalf("groups %d", len(g))
	}
	if m := wordMatch("", " "); m != 1 {
		t.Fatalf("two empty texts match fully: %v", m)
	}
}

type failing struct{ *fake }

func (failing) Generate(context.Context, llm.Request) (llm.Response, error) {
	return llm.Response{}, errors.New("model down")
}

func TestRestoreModelError(t *testing.T) {
	if _, _, err := Restore(context.Background(), failing{}, "m", []segment.Segment{{Text: bare}}); err == nil || !strings.Contains(err.Error(), "punctuate: model down") {
		t.Fatalf("err %v", err)
	}
}
