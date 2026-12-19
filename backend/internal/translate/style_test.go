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
