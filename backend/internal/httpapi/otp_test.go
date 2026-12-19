package httpapi

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"strconv"
	"sync"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/auth"
)

type capMailer struct {
	mu   sync.Mutex
	last map[string]string
}

func (m *capMailer) SendCode(_ context.Context, to, code string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.last == nil {
		m.last = map[string]string{}
	}
	m.last[to] = code
	return nil
}

func (m *capMailer) code(to string) string {
	m.mu.Lock()
	defer m.mu.Unlock()
	return m.last[to]
}

type fakeMinter struct{}

func (fakeMinter) CustomTokenWithEmail(_ context.Context, uid, email string) (string, error) {
	return "custom:" + uid + ":" + email, nil
}

func (e *env) withOTP() (*auth.OTP, *capMailer) {
	m := &capMailer{}
	o := &auth.OTP{Store: e.st, Redis: e.rdb, Mailer: m, Minter: fakeMinter{}, Secret: []byte("test-secret")}
	e.api.OTP = o
	return o, m
}

func wrongCode(code string) string {
	n, _ := strconv.Atoi(code)
	return fmt.Sprintf("%06d", (n+1)%1_000_000)
}

// Email codes: sends are capped per day as well as per hour, wrong guesses lock the
// address out for longer and longer, and a right code clears the count (final review #32).
func TestOTPDailyCapAndProgressiveLockout(t *testing.T) {
	e := setup(t)
	o, mail := e.withOTP()
	ctx := context.Background()
	const email = "learner@example.com"

	// Daily cap: 5 an hour, 10 a day (the hourly windows are reset by hand here).
	for i := range 10 {
		if i == 5 {
			e.rdb.Del(ctx, "otp:rl:email:"+email)
		}
		if err := o.Request(ctx, email, fmt.Sprintf("10.0.0.%d", i)); err != nil {
			t.Fatalf("send %d: %v", i+1, err)
		}
	}
	e.rdb.Del(ctx, "otp:rl:email:"+email)
	if err := o.Request(ctx, email, "10.0.1.1"); !errors.Is(err, auth.ErrRateLimited) {
		t.Fatalf("11th code in a day: %v", err)
	}
	if ttl := e.rdb.PTTL(ctx, "otp:rl:d:email:"+email).Val(); ttl <= 23*time.Hour {
		t.Fatalf("daily counter ttl %v", ttl)
	}
	e.rdb.Del(ctx, "otp:rl:d:email:"+email)

	// 7 wrong guesses: still allowed; the 8th locks for 15 minutes, even the right code.
	code := mail.code(email)
	for i := range 7 {
		if _, err := o.Verify(ctx, email, wrongCode(code), "10.0.2.1"); !errors.Is(err, auth.ErrCodeInvalid) {
			t.Fatalf("guess %d: %v", i+1, err)
		}
	}
	if _, err := o.Verify(ctx, email, wrongCode(code), "10.0.2.1"); !errors.Is(err, auth.ErrCodeInvalid) {
		t.Fatalf("8th guess: %v", err)
	}
	var locked *auth.LockedError
	if _, err := o.Verify(ctx, email, code, "10.0.2.1"); !errors.As(err, &locked) || locked.RetryAfter > 15*time.Minute || locked.RetryAfter < 14*time.Minute {
		t.Fatalf("after 8 wrong codes: %v", err)
	}
	if err := o.Request(ctx, email, "10.0.2.2"); !errors.As(err, &locked) {
		t.Fatalf("send while locked: %v", err)
	}
	// After the lock, 4 more wrong guesses lock for an hour.
	e.rdb.Del(ctx, "otp:lock:email:"+email)
	for range 4 {
		_, _ = o.Verify(ctx, email, "000000", "10.0.2.1")
	}
	if _, err := o.Verify(ctx, email, code, "10.0.2.1"); !errors.As(err, &locked) || locked.RetryAfter < 59*time.Minute {
		t.Fatalf("second lock: %v", err)
	}

	// A right code after the lock signs in and clears the address's count.
	e.rdb.Del(ctx, "otp:lock:email:"+email)
	must(t, o.Request(ctx, email, "10.0.3.1"))
	tok, err := o.Verify(ctx, email, mail.code(email), "10.0.3.1")
	if err != nil || tok == "" {
		t.Fatalf("right code: %q %v", tok, err)
	}
	if n := e.rdb.Exists(ctx, "otp:fail:email:"+email).Val(); n != 0 {
		t.Fatal("failure count kept after a successful sign-in")
	}

	// One IP guessing at many addresses is locked out after 30 wrong codes.
	for i := range 30 {
		_, err := o.Verify(ctx, fmt.Sprintf("u%d@example.com", i), "123456", "10.9.9.9")
		if !errors.Is(err, auth.ErrCodeInvalid) {
			t.Fatalf("ip guess %d: %v", i+1, err)
		}
	}
	if err := o.Request(ctx, "fresh@example.com", "10.9.9.9"); !errors.As(err, &locked) {
		t.Fatalf("locked IP can still ask for codes: %v", err)
	}
	if err := o.Request(ctx, "fresh@example.com", "10.9.9.10"); err != nil {
		t.Fatalf("other IP: %v", err)
	}
}

func TestOTPLockedHTTP(t *testing.T) {
	e := setup(t)
	e.withOTP()
	_, lo, _ := net.ParseCIDR("127.0.0.0/8")
	e.api.Cfg.TrustedProxies = []*net.IPNet{lo}
	post := func(path string, body any) (int, http.Header, apiError) {
		b, _ := json.Marshal(body)
		req, _ := http.NewRequest("POST", e.srv.URL+path, bytes.NewReader(b))
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("CF-Connecting-IP", "203.0.113.7")
		resp, err := http.DefaultClient.Do(req)
		must(t, err)
		defer resp.Body.Close()
		var out apiError
		_ = json.NewDecoder(resp.Body).Decode(&out)
		return resp.StatusCode, resp.Header, out
	}
	if code, _, _ := post("/v1/auth/email/start", map[string]string{"email": "x@example.com"}); code != 204 {
		t.Fatalf("start: %d", code)
	}
	for i := range 8 {
		if code, _, _ := post("/v1/auth/email/verify", map[string]string{"email": "x@example.com", "code": "999999x"}); code != 401 {
			t.Fatalf("wrong code %d: %d", i+1, code)
		}
	}
	code, h, body := post("/v1/auth/email/verify", map[string]string{"email": "x@example.com", "code": "123456"})
	if code != 429 || body.Error.Code != "locked" {
		t.Fatalf("locked verify: %d %+v", code, body)
	}
	if ra, _ := strconv.Atoi(h.Get("Retry-After")); ra < 14*60 || ra > 15*60 {
		t.Fatalf("Retry-After %q", h.Get("Retry-After"))
	}
	if code, _, body := post("/v1/auth/email/start", map[string]string{"email": "x@example.com"}); code != 429 || body.Error.Code != "locked" {
		t.Fatalf("locked start: %d %+v", code, body)
	}
}
