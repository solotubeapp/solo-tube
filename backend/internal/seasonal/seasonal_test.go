package seasonal

import (
	"math"
	"strconv"
	"testing"
	"time"
)

func at(s string) time.Time {
	t, err := time.ParseInLocation("2006-01-02 15:04", s, ICT)
	if err != nil {
		panic(err)
	}
	return t
}

func TestActiveAt(t *testing.T) {
	for _, c := range []struct {
		when, want string
	}{
		{"2026-12-14 23:59", ""},
		{"2026-12-15 00:00", Noel},
		{"2026-12-26 23:59", Noel},
		{"2026-12-27 00:00", NewYear},
		{"2027-01-01 12:00", NewYear},
		{"2027-01-03 23:59", NewYear},
		{"2027-01-04 00:00", ""},
		{"2027-01-30 00:00", Tet}, // 23 Chạp: Tết 2027 is 6 Feb
		{"2027-01-29 23:59", ""},
		{"2027-02-12 23:59", Tet},
		{"2027-02-13 00:00", ""},
		{"2027-09-05 00:00", TrungThu}, // Trung thu 2027 is 15 Sep
		{"2027-09-17 23:59", TrungThu},
		{"2027-09-18 00:00", ""},
		{"2027-10-24 00:00", Halloween},
		{"2027-10-31 23:59", Halloween},
		{"2027-11-01 00:00", ""},
		{"2028-01-19 00:00", Tet}, // Tết 2028 is 26 Jan
	} {
		w, ok := ActiveAt(at(c.when))
		got := ""
		if ok {
			got = w.Pack
		}
		if got != c.want {
			t.Errorf("%s: got %q, want %q", c.when, got, c.want)
		}
	}
	// Boundaries are in Vietnam time whatever zone the caller uses.
	utc := time.Date(2026, 12, 14, 17, 0, 0, 0, time.UTC) // 15 Dec 00:00 ICT
	if w, ok := ActiveAt(utc); !ok || w.Pack != Noel {
		t.Errorf("UTC instant at 00:00 ICT: %+v %v", w, ok)
	}
}

func TestWindowsNeverOverlap(t *testing.T) {
	ws := Schedule(at("2025-01-01 00:00"), 1000)
	if len(ws) < 5*(LastYear-FirstYear) {
		t.Fatalf("schedule too short: %d", len(ws))
	}
	for i := 1; i < len(ws); i++ {
		if ws[i].Start.Before(ws[i-1].End) {
			t.Errorf("%s %s overlaps %s %s", ws[i-1].Pack, ws[i-1].Start, ws[i].Pack, ws[i].Start)
		}
		if !ws[i].End.After(ws[i].Start) {
			t.Errorf("empty window %+v", ws[i])
		}
	}
	for _, w := range ws {
		if _, ok := Packs[w.Pack]; !ok {
			t.Errorf("window for unknown pack %q", w.Pack)
		}
	}
}

func TestScheduleStartsWithCurrentWindow(t *testing.T) {
	ws := Schedule(at("2027-01-02 10:00"), 3)
	if len(ws) != 3 || ws[0].Pack != NewYear || ws[1].Pack != Tet || ws[2].Pack != TrungThu {
		t.Fatalf("schedule: %+v", ws)
	}
}

func lum(hex string) float64 {
	v, err := strconv.ParseUint(hex[1:], 16, 32)
	if err != nil || len(hex) != 7 {
		panic("bad color " + hex)
	}
	ch := func(c uint64) float64 {
		s := float64(c) / 255
		if s <= 0.03928 {
			return s / 12.92
		}
		return math.Pow((s+0.055)/1.055, 2.4)
	}
	return 0.2126*ch(v>>16&0xff) + 0.7152*ch(v>>8&0xff) + 0.0722*ch(v&0xff)
}

func contrast(a, b string) float64 {
	la, lb := lum(a), lum(b)
	if la < lb {
		la, lb = lb, la
	}
	return (la + 0.05) / (lb + 0.05)
}

// Every text color must reach WCAG AA (4.5:1) on what it is drawn on: the accent on
// the page background and surfaces, banner text on both gradient ends, the emblem on
// its badge (3:1, a graphic).
func TestPackColorsMeetWCAG(t *testing.T) {
	pages := map[string][]string{"dark": {"#212121", "#2C2C2C"}, "light": {"#FFFFFF", "#F2F2F2"}}
	for id, p := range Packs {
		for name, c := range map[string]Colors{"dark": p.Dark, "light": p.Light} {
			for _, bg := range pages[name] {
				if r := contrast(c.Accent, bg); r < 4.5 {
					t.Errorf("%s/%s accent %s on %s: %.2f", id, name, c.Accent, bg, r)
				}
			}
			for _, bg := range []string{c.BannerFrom, c.BannerTo} {
				for _, fg := range []string{c.BannerTitle, c.BannerBody} {
					if r := contrast(fg, bg); r < 4.5 {
						t.Errorf("%s/%s banner text %s on %s: %.2f", id, name, fg, bg, r)
					}
				}
			}
			if r := contrast(c.BadgeInk, c.BadgeFill); r < 3 {
				t.Errorf("%s/%s badge %s on %s: %.2f", id, name, c.BadgeInk, c.BadgeFill, r)
			}
		}
		if p.ID != id || p.Playlist.Title == "" || p.Effect == "" {
			t.Errorf("pack %s incomplete: %+v", id, p)
		}
	}
}
