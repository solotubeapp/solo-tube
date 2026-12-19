package httpapi

import (
	"testing"
)

func TestSavedClipRequests(t *testing.T) {
	e := setup(t)
	const tok = "dev:clipreq"
	for _, c := range []struct{ method, path, code string }{
		{"GET", "/v1/clips/saved?cursor=nope", "bad_cursor"},
		{"PUT", "/v1/clips/bad/save", "bad_clip_id"},
		{"DELETE", "/v1/clips/bad/save", "bad_clip_id"},
		{"GET", "/v1/videos/bad/clips", "bad_video_id"},
	} {
		if code, _, b := e.raw(c.method, c.path, tok, "", nil); code != 400 || errCode(b) != c.code {
			t.Errorf("%s %s: %d %s", c.method, c.path, code, b)
		}
	}
}
