package main

import (
	"os"
	"strings"
	"testing"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

func TestPronunciationRows(t *testing.T) {
	rows, report, err := pronunciationRows("testdata/tips.jsonl", "testdata/manifest.json", "https://cdn.example.com/audio")
	if err != nil {
		t.Fatal(err)
	}
	got := map[string]store.PronUpdate{}
	for _, r := range rows {
		got[r.Lemma] = r
	}
	if len(rows) != 3 {
		t.Fatalf("rows = %+v", rows)
	}
	z := got["zebra"]
	if z.Tip == "" || z.AudioUS != "https://cdn.example.com/audio/v1/zebra/us.mp3" || z.AudioUK != "https://cdn.example.com/audio/v1/zebra/uk.mp3" {
		t.Fatalf("zebra = %+v", z)
	}
	if th := got["think"]; th.IPAUS != "/θɪŋk/" || th.AudioUS != "" || th.Meaning != "nghĩ; suy nghĩ" || th.Definition != "Dùng đầu óc để cân nhắc." || th.POS != "" {
		t.Fatalf("think = %+v", th)
	}
	if z.Meaning != "" || !strings.Contains(report, "2 tips, 1 meaning corrections") {
		t.Fatalf("zebra meaning %q, report %q", z.Meaning, report)
	}
	if a := got["apple"]; a.Tip != "" || a.AudioUK == "" {
		t.Fatalf("audio-only lemma = %+v", a)
	}
	if _, ok := got["half"]; ok || !strings.Contains(report, "without all 4 clips (audio skipped): half") {
		t.Fatalf("incomplete clip set not reported: %q", report)
	}
	if _, _, err := pronunciationRows("testdata/tips.jsonl", "testdata/manifest.json", ""); err == nil {
		t.Fatal("manifest without base URL accepted")
	}
	if rows, _, err := pronunciationRows("testdata/tips.jsonl", "", ""); err != nil || len(rows) != 2 {
		t.Fatalf("tips only: %d %v", len(rows), err)
	}
}

func TestPronunciationRowsBadFiles(t *testing.T) {
	dir := t.TempDir()
	bad := dir + "/bad.jsonl"
	if err := os.WriteFile(bad, []byte("{not json\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	if _, _, err := pronunciationRows(bad, "", ""); err == nil || !strings.Contains(err.Error(), "bad.jsonl") {
		t.Fatalf("bad tips: %v", err)
	}
	if _, _, err := pronunciationRows("testdata/tips.jsonl", dir+"/none.json", "https://x"); err == nil {
		t.Fatal("missing manifest accepted")
	}
	if _, _, err := pronunciationRows("testdata/tips.jsonl", bad, "https://x"); err == nil || !strings.Contains(err.Error(), "bad.jsonl") {
		t.Fatalf("bad manifest: %v", err)
	}
}
