package store

import (
	"math"
	"testing"
	"time"
)

func day(s string) time.Time {
	t, err := time.Parse(time.DateOnly, s)
	if err != nil {
		panic(err)
	}
	return t
}

func days(ss ...string) []time.Time {
	out := make([]time.Time, len(ss))
	for i, s := range ss {
		out[i] = day(s)
	}
	return out
}

func TestComputeStreak(t *testing.T) {
	cases := []struct {
		name          string
		days          []time.Time
		today         string
		current, best int
		todayActive   bool
	}{
		{"none", nil, "2026-12-18", 0, 0, false},
		{"today only", days("2026-12-18"), "2026-12-18", 1, 1, true},
		{"alive until the day ends", days("2026-12-16", "2026-12-17"), "2026-12-18", 2, 2, false},
		{"broken two days ago", days("2026-12-15", "2026-12-16"), "2026-12-18", 0, 2, false},
		{"best older than current", days("2026-12-01", "2026-12-02", "2026-12-03", "2026-12-17", "2026-12-18"), "2026-12-18", 2, 3, true},
		{"month boundary", days("2026-11-29", "2026-11-30", "2026-12-01"), "2026-12-01", 3, 3, true},
		{"year boundary", days("2025-12-31", "2026-01-01"), "2026-01-02", 2, 2, false},
		{"leap day", days("2028-02-28", "2028-02-29", "2028-03-01"), "2028-03-01", 3, 3, true},
		{"duplicates ignored", days("2026-12-17", "2026-12-17", "2026-12-18"), "2026-12-18", 2, 2, true},
		{"future days ignored", days("2026-12-18", "2026-12-19"), "2026-12-18", 1, 1, true},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			st := ComputeStreak(c.days, day(c.today))
			if st.Current != c.current || st.Best != c.best || st.TodayActive != c.todayActive || st.Today != c.today {
				t.Fatalf("got %+v, want current=%d best=%d today=%v", st, c.current, c.best, c.todayActive)
			}
		})
	}
}

func TestClampCard(t *testing.T) {
	at := time.Date(2026, 12, 18, 10, 0, 0, 0, time.UTC)
	nan, huge, neg := math.NaN(), 1e9, -3.0
	step := int16(99)
	c := ClampCard(Card{State: 9, Step: &step, Stability: &nan, Difficulty: &huge, Due: at.Add(-time.Hour), Reps: -1, Lapses: 5}, at)
	if c.State != CardLearning || c.Step == nil || *c.Step != 0 {
		t.Fatalf("state/step not clamped: %+v", c)
	}
	if *c.Stability != minStability || *c.Difficulty != maxDifficulty {
		t.Fatalf("stability/difficulty not clamped: %v %v", *c.Stability, *c.Difficulty)
	}
	if !c.Due.Equal(at) || !c.LastReview.Equal(at) || c.Reps != 0 || c.Lapses != 0 {
		t.Fatalf("due/last review/reps not clamped: %+v", c)
	}
	far := at.AddDate(200, 0, 0)
	c = ClampCard(Card{State: CardReview, Step: &step, Stability: &neg, Due: far, Reps: 3, Lapses: 1}, at)
	if c.Step != nil || *c.Stability != minStability || *c.Difficulty != 5 {
		t.Fatalf("review card: %+v", c)
	}
	if !c.Due.Equal(at.Add(maxIntervalD * 24 * time.Hour)) {
		t.Fatalf("due beyond max interval kept: %v", c.Due)
	}
	if c.Reps != 3 || c.Lapses != 1 {
		t.Fatalf("valid counters changed: %+v", c)
	}
}
