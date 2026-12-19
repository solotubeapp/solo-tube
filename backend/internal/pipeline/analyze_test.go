package pipeline

import (
	"math"
	"strings"
	"testing"
)

func i16(v int16) *int16 { return &v }

func TestClassifyPromptHasNoRetiredTopic(t *testing.T) {
	if strings.Contains(classifySystem, "tv (") || strings.Contains(classifySystem, "TV Shows") {
		t.Fatal("classifier prompt still offers the retired TV Shows topic")
	}
	if _, ok := topicSlugs["tv"]; ok {
		t.Fatal(`"tv" still maps to a topic`)
	}
	if len(topicSlugs) != 9 {
		t.Fatalf("%d topics, want 9", len(topicSlugs))
	}
	for slug, id := range topicSlugs {
		if id == 7 || !strings.Contains(classifySystem, slug+" (") {
			t.Errorf("topic %s (%d): retired or missing from the prompt", slug, id)
		}
	}
}

func TestTopicWeights(t *testing.T) {
	near := func(a float32, b float64) bool { return math.Abs(float64(a)-b) < 1e-6 }

	// tv from an old prompt is dropped like an unknown slug; the rest sum to 1.
	got := topicWeights([]weightedSlug{{"tv", 0.5}, {"movies", 0.3}, {"fun", 0.2}}, i16(2))
	if len(got) != 2 || !near(got[8], 0.6) || !near(got[10], 0.4) {
		t.Fatalf("tv dropped: %v", got)
	}
	// Below 0.2 and unknown slugs are dropped; a repeated slug adds up.
	got = topicWeights([]weightedSlug{{"tech", 0.3}, {"tech", 0.3}, {"science", 0.1}, {"cars", 0.9}}, nil)
	if len(got) != 1 || !near(got[2], 1) {
		t.Fatalf("filter: %v", got)
	}
	// Only tv: the channel's default topic.
	if got = topicWeights([]weightedSlug{{"tv", 1}}, i16(6)); len(got) != 1 || got[6] != 1 {
		t.Fatalf("fallback: %v", got)
	}
	// A retired (or unknown) default is not used: nothing, the video keeps its topics.
	if got = topicWeights([]weightedSlug{{"tv", 1}}, i16(7)); len(got) != 0 {
		t.Fatalf("retired default used: %v", got)
	}
	if got = topicWeights(nil, i16(42)); len(got) != 0 {
		t.Fatalf("unknown default used: %v", got)
	}
	if got = topicWeights(nil, nil); len(got) != 0 {
		t.Fatalf("no default: %v", got)
	}
}
