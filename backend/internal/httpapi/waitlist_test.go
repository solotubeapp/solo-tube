package httpapi

import (
	"context"
	"net/http"
	"testing"
)

func TestLaunchNotify(t *testing.T) {
	e := setup(t)
	ctx := context.Background()

	if c := e.do("POST", "/v1/public/launch-notify", "", map[string]string{"email": " Quoc@Example.COM ", "locale": "vi", "source": "pricing"}, nil); c != http.StatusNoContent {
		t.Fatalf("signup: %d", c)
	}
	// Signing up again is fine and does not add a row; unknown locale/source fall back.
	if c := e.do("POST", "/v1/public/launch-notify", "", map[string]string{"email": "quoc@example.com", "locale": "fr", "source": "spam"}, nil); c != http.StatusNoContent {
		t.Fatalf("again: %d", c)
	}
	n, err := e.st.LaunchWaitlistCount(ctx)
	must(t, err)
	if n != 1 {
		t.Fatalf("count = %d, want 1", n)
	}
	var locale, source string
	must(t, e.st.Pool.QueryRow(ctx, `SELECT locale, source FROM launch_waitlist WHERE email = 'quoc@example.com'`).Scan(&locale, &source))
	if locale != "en" || source != "other" {
		t.Fatalf("row = %s/%s", locale, source)
	}
	for _, body := range []any{map[string]string{"email": "not-an-email"}, map[string]string{"email": "a@b"}, "garbage"} {
		if c := e.do("POST", "/v1/public/launch-notify", "", body, nil); c != http.StatusBadRequest {
			t.Fatalf("bad body %v: %d", body, c)
		}
	}
	for _, src := range []string{"hero", "download", "premium"} {
		if c := e.do("POST", "/v1/public/launch-notify", "", map[string]string{"email": src + "@example.com", "locale": "vi", "source": src}, nil); c != http.StatusNoContent {
			t.Fatalf("%s: %d", src, c)
		}
	}
	// The store fails (the table is gone): a plain 500, nothing about the address.
	_, err = e.st.Pool.Exec(ctx, `DROP TABLE launch_waitlist`)
	must(t, err)
	if c := e.do("POST", "/v1/public/launch-notify", "", map[string]string{"email": "late@example.com"}, nil); c != http.StatusInternalServerError {
		t.Fatalf("store down: %d", c)
	}
}
