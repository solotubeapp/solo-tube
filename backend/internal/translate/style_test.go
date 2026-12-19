package translate

import (
	"strings"
	"testing"

	"github.com/solotubeapp/solo-tube/backend/internal/segment"
)

func TestStylePrompts(t *testing.T) {
	for _, st := range []segment.Style{"", segment.Short, segment.Long} {
		layout, length := styleText(st)
		sys := render(render(translateSystem, map[string]string{"LAYOUT": layout, "LENGTH": length}),
			map[string]string{"LANG": "Vietnamese", "LANG_RULES": ""})
		if strings.Contains(sys, "{{") {
			t.Fatalf("%q: unfilled placeholder in %s", st, sys)
		}
		long := strings.Contains(sys, "two short lines")
		if long != (st == segment.Long) {
			t.Errorf("%q: long wording = %v", st, long)
		}
	}
}

func TestRenumberedChunkIsRekeyed(t *testing.T) {
	var ch []segment.Cue
	want := map[int]string{}
	var items []item
	words := []string{"alpha", "bravo", "charlie", "delta", "echo", "foxtrot", "golf", "hotel", "india", "juliet"}
	for i := 0; i < 50; i++ {
		text := "the " + words[i%10] + " line of part " + words[i/10]
		ch = append(ch, segment.Cue{ID: 701 + i, Text: text})
		want[701+i] = text
		if i == 10 {
			continue // the model skipped one line
		}
		items = append(items, item{ID: 1 + i, EN: text, TR: "dòng " + text})
	}
	k, ok := inferOffset(items, ch)
	if !ok || k != 700 {
		t.Fatalf("offset %d ok=%v", k, ok)
	}
	out, sh := matchItems(items, want, k, strictEcho)
	if sh != 0 || len(out) != 49 || out[712] != "dòng "+want[712] {
		t.Fatalf("sh=%d len=%d", sh, len(out))
	}
	// A drifting answer (no single offset) is not re-keyed.
	for i := 20; i < len(items); i++ {
		items[i].ID += 3
	}
	if _, ok := inferOffset(items, ch); ok {
		t.Fatal("drifting chunk accepted")
	}
}
