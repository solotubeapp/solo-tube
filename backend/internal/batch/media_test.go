package batch

import (
	"context"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"testing"
)

// TestExecMediaWithRealFFmpeg encodes, probes and cuts a generated file: tones with
// silences at 5 s and 12 s. Skipped when ffmpeg is not installed.
func TestExecMediaWithRealFFmpeg(t *testing.T) {
	ff, err := exec.LookPath("ffmpeg")
	if err != nil {
		t.Skip("ffmpeg not installed")
	}
	dir := t.TempDir()
	src := filepath.Join(dir, "src.wav")
	// 0-4.5 tone, 4.5-5.5 silence, 5.5-11.5 tone, 11.5-12.5 silence, 12.5-20 tone.
	gen := exec.Command(ff, "-nostdin", "-loglevel", "error", "-f", "lavfi", "-i",
		"sine=frequency=440:sample_rate=44100:duration=20", "-af",
		"volume=enable='between(t,4.5,5.5)+between(t,11.5,12.5)':volume=0", "-ac", "2", src)
	if out, err := gen.CombinedOutput(); err != nil {
		t.Fatalf("generate: %v %s", err, out)
	}
	m := ExecMedia{FFmpeg: ff}
	ctx := context.Background()
	enc := filepath.Join(dir, "audio.ogg")
	if err := m.Encode(ctx, src, enc); err != nil {
		t.Fatal(err)
	}
	dur, sil, err := m.Probe(ctx, enc)
	if err != nil {
		t.Fatal(err)
	}
	if math.Abs(dur-20) > 0.2 || len(sil) != 2 {
		t.Fatalf("dur %v silences %v", dur, sil)
	}
	spans := PlanChunks(dur, sil, 8, 10)
	if len(spans) != 3 || math.Abs(spans[0].End-5) > 0.3 || math.Abs(spans[1].End-12) > 0.3 {
		t.Fatalf("spans %v", spans)
	}
	part := filepath.Join(dir, "chunk.ogg")
	if err := m.Cut(ctx, enc, part, spans[1].Start, spans[1].Len()); err != nil {
		t.Fatal(err)
	}
	d2, _, err := m.Probe(ctx, part)
	if err != nil || math.Abs(d2-spans[1].Len()) > 0.3 {
		t.Fatalf("cut duration %v want %v (%v)", d2, spans[1].Len(), err)
	}
	if fi, _ := os.Stat(enc); fi.Size() > 200_000 {
		t.Fatalf("encoded file too big: %d", fi.Size())
	}
}

// TestCutIsSampleAccurate: a beep at 130.0 s must sit at 130.0-start in the chunk
// (stream copy would snap the start back to an Ogg page, up to 1 s early).
func TestCutIsSampleAccurate(t *testing.T) {
	ff, err := exec.LookPath("ffmpeg")
	if err != nil {
		t.Skip("ffmpeg not installed")
	}
	dir := t.TempDir()
	src := filepath.Join(dir, "src.wav")
	gen := exec.Command(ff, "-nostdin", "-loglevel", "error", "-f", "lavfi", "-i",
		"sine=frequency=440:sample_rate=16000:duration=200", "-af",
		"volume=enable='not(between(t,130,130.5))':volume=0", src)
	if out, err := gen.CombinedOutput(); err != nil {
		t.Fatalf("generate: %v %s", err, out)
	}
	m := ExecMedia{FFmpeg: ff}
	ctx := context.Background()
	enc := filepath.Join(dir, "audio.ogg")
	if err := m.Encode(ctx, src, enc); err != nil {
		t.Fatal(err)
	}
	part := filepath.Join(dir, "chunk.ogg")
	start := 123.456
	if err := m.Cut(ctx, enc, part, start, 20); err != nil {
		t.Fatal(err)
	}
	_, sil, err := m.Probe(ctx, part)
	if err != nil || len(sil) == 0 {
		t.Fatalf("probe: %v %v", sil, err)
	}
	beep := sil[0].End // first silence ends where the beep starts
	if want := 130 - start; math.Abs(beep-want) > 0.05 {
		t.Fatalf("beep at %.3f s in the chunk, want %.3f", beep, want)
	}
}
