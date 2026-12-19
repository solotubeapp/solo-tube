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

func TestMatchByEchoRenumberedChunk(t *testing.T) {
	var ch []segment.Cue
	var items []item
	for i := 0; i < 50; i++ {
		ch = append(ch, segment.Cue{ID: 701 + i, Text: "line number " + strings.Repeat("x", i%7) + string(rune('a'+i%26))})
		if i == 10 {
			continue // the model skipped one line
		}
		items = append(items, item{ID: 1 + i, EN: ch[i].Text, TR: "dòng"})
	}
	out := matchByEcho(items, ch)
	if len(out) != 49 {
		t.Fatalf("matched %d", len(out))
	}
	if _, ok := out[711]; ok {
		t.Fatal("skipped line got a translation")
	}
	if _, ok := out[712]; !ok {
		t.Fatal("line after the gap lost")
	}
}
