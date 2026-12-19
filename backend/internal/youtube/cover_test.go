package youtube

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
)

type roundTrip func(*http.Request) (*http.Response, error)

func (f roundTrip) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

type badBody struct{}

func (badBody) Read([]byte) (int, error) { return 0, errors.New("reset") }
func (badBody) Close() error             { return nil }

func TestGetFailures(t *testing.T) {
	ctx := context.Background()
	c := &Client{Key: "secret", BaseURL: "http://\x7f"}
	if _, err := c.ResolveChannel(ctx, "UCabcdefghijklmnopqrstuv"); err == nil {
		t.Fatal("bad base URL accepted")
	}
	c.BaseURL = "https://yt.example"
	c.HTTP = &http.Client{Transport: roundTrip(func(*http.Request) (*http.Response, error) { return nil, errors.New("dial refused") })}
	if _, err := c.ResolveChannel(ctx, "@x"); err == nil || !strings.Contains(err.Error(), "youtube channels") || strings.Contains(err.Error(), "secret") {
		t.Fatalf("transport: %v", err)
	}
	c.HTTP = &http.Client{Transport: roundTrip(func(*http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: 200, Body: badBody{}, Header: http.Header{}}, nil
	})}
	if _, err := c.ResolveChannel(ctx, "@x"); err == nil || err.Error() != "reset" {
		t.Fatalf("body: %v", err)
	}
	c.HTTP = &http.Client{Transport: roundTrip(func(*http.Request) (*http.Response, error) {
		return &http.Response{StatusCode: 403, Body: io.NopCloser(strings.NewReader(strings.Repeat("q", 400))), Header: http.Header{}}, nil
	})}
	_, err := c.ResolveChannel(ctx, "@x")
	if err == nil || !strings.HasSuffix(err.Error(), "HTTP 403: "+strings.Repeat("q", 300)) {
		t.Fatalf("status: %v", err)
	}
}

func TestResolveChannelReferences(t *testing.T) {
	var got []string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		got = append(got, q.Get("id")+q.Get("forHandle"))
		_ = json.NewEncoder(w).Encode(map[string]any{"items": []any{map[string]any{"id": "UCabcdefghijklmnopqrstuv"}}})
	}))
	defer srv.Close()
	c := &Client{Key: "k", BaseURL: srv.URL, HTTP: srv.Client()}
	for _, ref := range []string{"https://www.youtube.com/channel/UCabcdefghijklmnopqrstuv", "easyenglish", "https://www.youtube.com/@easy/videos"} {
		if _, err := c.ResolveChannel(context.Background(), ref); err != nil {
			t.Fatal(ref, err)
		}
	}
	if strings.Join(got, ",") != "UCabcdefghijklmnopqrstuv,@easyenglish,@easy" {
		t.Fatalf("queries %v", got)
	}
	if _, err := c.ResolveChannel(context.Background(), "https://www.youtube.com/c/legacy"); err == nil || !strings.Contains(err.Error(), "unsupported channel url") {
		t.Fatal(err)
	}
}

func TestUploadIDsPages(t *testing.T) {
	var tokens []string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		tok := r.URL.Query().Get("pageToken")
		tokens = append(tokens, tok)
		var items []any
		for i := range 3 {
			items = append(items, map[string]any{"contentDetails": map[string]any{"videoId": fmt.Sprintf("v%s%d", tok, i)}})
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"items": items, "nextPageToken": tok + "n"})
	}))
	defer srv.Close()
	c := &Client{Key: "k", BaseURL: srv.URL, HTTP: srv.Client()}
	ids, err := c.UploadIDs(context.Background(), "UU", 5)
	if err != nil || len(ids) != 5 || ids[4] != "vn1" || strings.Join(tokens, ",") != ",n" {
		t.Fatalf("%v %v pages %q", ids, err, tokens)
	}
}

// VetChannel stops at the first failing API call.
func TestVetChannelFailures(t *testing.T) {
	for _, failing := range []string{"/playlistItems", "/videos"} {
		srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.URL.Path == failing {
				http.Error(w, "quota", http.StatusForbidden)
				return
			}
			body := map[string]any{"items": []any{map[string]any{"id": "UCabcdefghijklmnopqrstuv",
				"contentDetails": map[string]any{"relatedPlaylists": map[string]any{"uploads": "UUabc"}}}}}
			if r.URL.Path == "/playlistItems" {
				body = map[string]any{"items": []any{map[string]any{"contentDetails": map[string]any{"videoId": "v1"}}}}
			}
			_ = json.NewEncoder(w).Encode(body)
		}))
		c := &Client{Key: "k", BaseURL: srv.URL, HTTP: srv.Client()}
		if _, _, err := c.VetChannel(context.Background(), "UCabcdefghijklmnopqrstuv"); err == nil || !strings.Contains(err.Error(), "HTTP 403") {
			t.Errorf("%s: %v", failing, err)
		}
		srv.Close()
	}
}

func TestThumbnailsAndNew(t *testing.T) {
	var th thumbs
	if th.best() != "" || th.small() != "" {
		t.Fatal("empty thumbnails")
	}
	th.High.URL, th.Medium.URL, th.Maxres.URL = "h", "m", "x"
	if th.best() != "x" || th.small() != "m" {
		t.Fatal(th.best(), th.small())
	}
	if c := New("k"); c.Key != "k" || !strings.HasPrefix(c.BaseURL, "https://www.googleapis.com/") || c.HTTP.Timeout == 0 {
		t.Fatalf("%+v", c)
	}
}
