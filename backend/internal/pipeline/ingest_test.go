package pipeline

import "testing"

// The hourly metadata refresh grows with the catalog so every video is refreshed within
// the cycle (well inside the 30 days the YouTube API terms allow), within fixed bounds.
func TestMetadataRunCap(t *testing.T) {
	runs := int64(metadataCycle.Hours())
	for _, c := range []struct {
		videos int64
		want   int
	}{
		{0, metadataRunMin},
		{100_000, metadataRunMin},
		{2_000_000, 4167}, // ceil(2M / 480)
		{10_000_000, 20834},
		{1_000_000_000, metadataRunMax},
	} {
		got := MetadataRunCap(c.videos)
		if got != c.want {
			t.Errorf("MetadataRunCap(%d) = %d, want %d", c.videos, got, c.want)
		}
		if c.videos > 0 && got < metadataRunMax && int64(got)*runs < c.videos {
			t.Errorf("%d videos: %d per run does not cover the catalog in %d runs", c.videos, got, runs)
		}
	}
}
