package httpapi

import (
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
)

type failingTemplate struct{}

func (failingTemplate) Execute(io.Writer, any) error { return errors.New("template broke") }

// A landing page that cannot be rendered is an internal error.
func TestLandingRenderFailure(t *testing.T) {
	e := setup(t)
	_, l := e.link("dev:render", map[string]any{"kind": "video", "video_id": "vid00000001"})
	saved := landingTmpl
	landingTmpl = failingTemplate{}
	defer func() { landingTmpl = saved }()
	if code, _, _ := e.page("/s/"+l.ID, browserUA); code != 500 {
		t.Fatalf("render failure: %d", code)
	}
}

// The caller's existing link with an unreadable stored target cannot be returned.
func TestPostLinkUnreadableExisting(t *testing.T) {
	e := setup(t)
	body := map[string]any{"kind": "video", "video_id": "vid00000001"}
	if code, _ := e.link("dev:corrupt", body); code != 200 {
		t.Fatal(code)
	}
	_, err := e.st.Pool.Exec(e.t.Context(), `UPDATE short_links SET target = '[1]'`)
	must(t, err)
	if code, out := e.link("dev:corrupt", body); code != 500 || out.Error.Code != "internal" {
		t.Fatalf("%d %+v", code, out)
	}
}

func TestPublicJSONFailures(t *testing.T) {
	e := setup(t)
	// A value that has no JSON form.
	w := httptest.NewRecorder()
	e.api.writePublic(w, httptest.NewRequest(http.MethodGet, "/v1/public/x", nil), map[string]any{"bad": make(chan int)})
	if w.Code != 500 {
		t.Fatalf("unencodable: %d", w.Code)
	}
	// The sitemap's topic list fails.
	restore := e.failQuery("topics", "%")
	defer restore()
	if code := e.do("GET", "/v1/public/sitemap", "", nil, nil); code != 500 {
		t.Fatalf("sitemap: %d", code)
	}
}
