// Package seasonal defines the seasonal theme packs (Noel, New Year, Tết, Trung thu,
// Halloween) and when each one is shown. Dates are in Vietnam time (UTC+7, no DST).
//
// Tết and Trung thu follow the Vietnamese lunar calendar. Their dates come from a table
// computed with Hồ Ngọc Đức's algorithm for UTC+7 (the calendar Vietnam uses; it differs
// from the Chinese one in some years, e.g. Tết 2030 is 2 Feb in Vietnam, 3 Feb in China).
// lunar_test.go recomputes every entry with that algorithm.
package seasonal

import (
	"sort"
	"time"
)

// ICT is Asia/Ho_Chi_Minh. A fixed zone: Vietnam has no daylight saving time, and the
// binaries must not depend on the host's tz database.
var ICT = time.FixedZone("ICT", 7*3600)

// Pack ids. The app knows these ids and ships the matching header art; it ignores ids
// it does not know.
const (
	Noel      = "noel"
	NewYear   = "new_year"
	Tet       = "tet"
	TrungThu  = "trung_thu"
	Halloween = "halloween"
)

// Colors are the pack's accents for one brightness. Every text color meets WCAG AA
// (4.5:1) on the background it is drawn on (see seasonal_test.go).
type Colors struct {
	Accent       string `json:"accent"`        // text/icon accent on the page background
	BannerFrom   string `json:"banner_from"`   // playlist banner gradient
	BannerTo     string `json:"banner_to"`     //
	BannerBorder string `json:"banner_border"` // 1 px border, decorative
	BannerTitle  string `json:"banner_title"`  // banner title text
	BannerBody   string `json:"banner_body"`   // banner subtitle text
	BadgeFill    string `json:"badge_fill"`    // the square badge with the pack's emblem
	BadgeInk     string `json:"badge_ink"`     // the emblem on the badge
}

// Playlist is a pack's themed playlist: curated videos (seasonal_playlist_items) first,
// then ready videos carrying one of Tags.
type Playlist struct {
	Title    string   `json:"title"`
	Subtitle string   `json:"subtitle"`
	Tags     []string `json:"-"`
}

// Pack is one seasonal theme.
type Pack struct {
	ID       string   `json:"id"`
	Name     string   `json:"name"`
	Effect   string   `json:"effect"` // snow | fireworks | blossoms | lanterns | bats
	Dark     Colors   `json:"dark"`
	Light    Colors   `json:"light"`
	Playlist Playlist `json:"playlist"`
}

// Packs lists every pack by id.
var Packs = map[string]Pack{
	Noel: {
		ID: Noel, Name: "Noel", Effect: "snow",
		Dark: Colors{Accent: "#F2A7A0", BannerFrom: "#0E3B2C", BannerTo: "#155238", BannerBorder: "#C9A45C",
			BannerTitle: "#F6E7B4", BannerBody: "#D3E6DA", BadgeFill: "#C9A45C", BadgeInk: "#0E3B2C"},
		Light: Colors{Accent: "#B3261E", BannerFrom: "#EEF6F1", BannerTo: "#E0EFE6", BannerBorder: "#C9A45C",
			BannerTitle: "#0E3B2C", BannerBody: "#2F4F40", BadgeFill: "#155238", BadgeInk: "#F6E7B4"},
		Playlist: Playlist{Title: "Christmas playlist", Subtitle: "Holiday stories, songs and traditions",
			Tags: []string{"christmas", "holidays", "winter"}},
	},
	NewYear: {
		ID: NewYear, Name: "New Year", Effect: "fireworks",
		Dark: Colors{Accent: "#F2D06B", BannerFrom: "#141B3A", BannerTo: "#24306A", BannerBorder: "#C9A45C",
			BannerTitle: "#FFE3A3", BannerBody: "#D5DAF0", BadgeFill: "#C9A45C", BadgeInk: "#141B3A"},
		Light: Colors{Accent: "#8A6100", BannerFrom: "#EFF1FA", BannerTo: "#E2E6F6", BannerBorder: "#C9A45C",
			BannerTitle: "#1E2A5E", BannerBody: "#3A4470", BadgeFill: "#24306A", BadgeInk: "#FFE3A3"},
		Playlist: Playlist{Title: "New Year playlist", Subtitle: "Fresh starts, goals and good habits",
			Tags: []string{"new-year", "goals", "habits", "productivity"}},
	},
	Tet: {
		ID: Tet, Name: "Tết", Effect: "blossoms",
		Dark: Colors{Accent: "#F7C873", BannerFrom: "#5A1414", BannerTo: "#8A1F1F", BannerBorder: "#B8862B",
			BannerTitle: "#FFE7A3", BannerBody: "#F5D9C8", BadgeFill: "#B8862B", BadgeInk: "#5A1414"},
		Light: Colors{Accent: "#A8201A", BannerFrom: "#FDEEE6", BannerTo: "#F9DFD2", BannerBorder: "#D9A54A",
			BannerTitle: "#7A1515", BannerBody: "#5E3427", BadgeFill: "#8A1F1F", BadgeInk: "#FFE7A3"},
		Playlist: Playlist{Title: "Tết playlist", Subtitle: "Lunar New Year around the world",
			Tags: []string{"lunar-new-year", "tet", "chinese-new-year", "family"}},
	},
	TrungThu: {
		ID: TrungThu, Name: "Trung thu", Effect: "lanterns",
		Dark: Colors{Accent: "#FFB86B", BannerFrom: "#1B1E3F", BannerTo: "#302B5E", BannerBorder: "#E89A3C",
			BannerTitle: "#FFD9A0", BannerBody: "#E0DAF0", BadgeFill: "#E89A3C", BadgeInk: "#1B1E3F"},
		Light: Colors{Accent: "#9A4A00", BannerFrom: "#FFF5E8", BannerTo: "#FDE8CC", BannerBorder: "#E89A3C",
			BannerTitle: "#5C2C00", BannerBody: "#5A4030", BadgeFill: "#302B5E", BadgeInk: "#FFD9A0"},
		Playlist: Playlist{Title: "Mid-Autumn playlist", Subtitle: "Moon festivals, mooncakes and stories",
			Tags: []string{"mid-autumn", "moon", "festival", "mooncake"}},
	},
	Halloween: {
		ID: Halloween, Name: "Halloween", Effect: "bats",
		Dark: Colors{Accent: "#FFA552", BannerFrom: "#1F1430", BannerTo: "#3A1F4D", BannerBorder: "#E07B24",
			BannerTitle: "#FFC48A", BannerBody: "#E3D6EE", BadgeFill: "#E07B24", BadgeInk: "#1F1430"},
		Light: Colors{Accent: "#9C4200", BannerFrom: "#FFF2E8", BannerTo: "#FBE4D3", BannerBorder: "#E07B24",
			BannerTitle: "#5A2600", BannerBody: "#5C3A2E", BadgeFill: "#3A1F4D", BadgeInk: "#FFC48A"},
		Playlist: Playlist{Title: "Halloween playlist", Subtitle: "Spooky stories, history and costumes",
			Tags: []string{"halloween", "horror", "spooky"}},
	},
}

// Window is a period [Start, End) in which a pack is shown.
type Window struct {
	Pack  string    `json:"id"`
	Start time.Time `json:"starts_at"`
	End   time.Time `json:"ends_at"`
}

// Contains reports whether t falls in the window.
func (w Window) Contains(t time.Time) bool { return !t.Before(w.Start) && t.Before(w.End) }

// lunar holds Tết (1st day of the 1st lunar month) and Trung thu (15th day of the 8th
// lunar month) per Gregorian year, in Vietnam's calendar.
var lunar = map[int]struct{ tet, trungThu [2]int }{
	2025: {[2]int{1, 29}, [2]int{10, 6}},
	2026: {[2]int{2, 17}, [2]int{9, 25}},
	2027: {[2]int{2, 6}, [2]int{9, 15}},
	2028: {[2]int{1, 26}, [2]int{10, 3}},
	2029: {[2]int{2, 13}, [2]int{9, 22}},
	2030: {[2]int{2, 2}, [2]int{9, 12}},
	2031: {[2]int{1, 23}, [2]int{10, 1}},
	2032: {[2]int{2, 11}, [2]int{9, 19}},
	2033: {[2]int{1, 31}, [2]int{9, 8}},
	2034: {[2]int{2, 19}, [2]int{9, 26}},
	2035: {[2]int{2, 8}, [2]int{9, 16}},
	2036: {[2]int{1, 28}, [2]int{10, 4}},
	2037: {[2]int{2, 15}, [2]int{9, 24}},
	2038: {[2]int{2, 4}, [2]int{9, 13}},
	2039: {[2]int{1, 24}, [2]int{10, 2}},
	2040: {[2]int{2, 12}, [2]int{9, 20}},
}

// FirstYear and LastYear bound the years with known lunar dates.
const (
	FirstYear = 2025
	LastYear  = 2040
)

func day(y int, m time.Month, d int) time.Time { return time.Date(y, m, d, 0, 0, 0, 0, ICT) }

// TetDate returns the first day of Tết in year y (false outside the table).
func TetDate(y int) (time.Time, bool) {
	l, ok := lunar[y]
	return day(y, time.Month(l.tet[0]), l.tet[1]), ok
}

// TrungThuDate returns the Mid-Autumn Festival day in year y (false outside the table).
func TrungThuDate(y int) (time.Time, bool) {
	l, ok := lunar[y]
	return day(y, time.Month(l.trungThu[0]), l.trungThu[1]), ok
}

// WindowsStartingIn lists the windows that start in Gregorian year y, in order:
//
//	Tết        23 Chạp (Ông Công Ông Táo, 7 days before Tết) to the end of mùng 7
//	Trung thu  10 days before the 15th of the 8th month to 2 days after
//	Halloween  24 October to the end of 31 October
//	Noel       15 December to the end of 26 December
//	New Year   27 December to the end of 3 January
//
// Tết never overlaps New Year: the earliest possible Tết (21 January) starts its window
// on 14 January.
func WindowsStartingIn(y int) []Window {
	var ws []Window
	if t, ok := TetDate(y); ok {
		ws = append(ws, Window{Tet, t.AddDate(0, 0, -7), t.AddDate(0, 0, 7)})
	}
	if t, ok := TrungThuDate(y); ok {
		ws = append(ws, Window{TrungThu, t.AddDate(0, 0, -10), t.AddDate(0, 0, 3)})
	}
	ws = append(ws,
		Window{Halloween, day(y, time.October, 24), day(y, time.November, 1)},
		Window{Noel, day(y, time.December, 15), day(y, time.December, 27)},
		Window{NewYear, day(y, time.December, 27), day(y+1, time.January, 4)},
	)
	sort.Slice(ws, func(i, j int) bool { return ws[i].Start.Before(ws[j].Start) })
	return ws
}

// ActiveAt returns the window that contains t, if any.
func ActiveAt(t time.Time) (Window, bool) {
	y := t.In(ICT).Year()
	for _, yy := range []int{y - 1, y} { // New Year starts in the previous year
		for _, w := range WindowsStartingIn(yy) {
			if w.Contains(t) {
				return w, true
			}
		}
	}
	return Window{}, false
}

// Schedule lists the windows that have not ended at from, in order, up to n.
func Schedule(from time.Time, n int) []Window {
	var out []Window
	for y := from.In(ICT).Year() - 1; y <= LastYear && len(out) < n; y++ {
		for _, w := range WindowsStartingIn(y) {
			if w.End.After(from) && len(out) < n {
				out = append(out, w)
			}
		}
	}
	return out
}
