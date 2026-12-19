package store

import (
	"strings"
	"testing"
)

func TestPartitionIndexName(t *testing.T) {
	if n := partitionIndexName("events_user_clip_view_idx", "events_2026_12"); n != "events_2026_12_user_clip_view_idx" {
		t.Fatal(n)
	}
	// A partition name without "_" keeps the whole parent index name.
	if n := partitionIndexName("big_idx", "archive"); n != "archive_big_idx" {
		t.Fatal(n)
	}
	// Cut to Postgres' 63-byte identifier limit.
	n := partitionIndexName("events_"+strings.Repeat("x", 60), "events_2026_12")
	if len(n) != 63 || !strings.HasPrefix(n, "events_2026_12_xxx") {
		t.Fatal(n, len(n))
	}
}
