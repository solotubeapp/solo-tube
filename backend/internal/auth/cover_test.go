package auth

import (
	"bufio"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"encoding/base64"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"math/big"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/testutil"
)

// --- Firebase, against a fake Auth emulator --------------------------------------

// fakeEmulator plays the Firebase Auth emulator's REST API: accounts:lookup knows the
// uids in users (disabled ones too), accounts:delete answers USER_NOT_FOUND for unknown
// uids and HTTP 400 for "broken".
type fakeEmulator struct {
	mu       sync.Mutex
	users    map[string]bool // uid -> disabled
	deleted  []string
	lookupOK bool
}

func (f *fakeEmulator) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	f.mu.Lock()
	defer f.mu.Unlock()
	var body map[string]any
	_ = json.NewDecoder(r.Body).Decode(&body)
	uid, _ := body["localId"].(string) // accounts:delete
	if ids, ok := body["localId"].([]any); ok && len(ids) > 0 {
		uid, _ = ids[0].(string) // accounts:lookup
	}
	fail := func(msg string) {
		w.WriteHeader(http.StatusBadRequest)
		fmt.Fprintf(w, `{"error":{"message":%q}}`, msg)
	}
	switch {
	case strings.HasSuffix(r.URL.Path, "/accounts:lookup"):
		disabled, ok := f.users[uid]
		if !ok {
			fail("USER_NOT_FOUND")
			return
		}
		fmt.Fprintf(w, `{"users":[{"localId":%q,"disabled":%v}]}`, uid, disabled)
	case strings.HasSuffix(r.URL.Path, "/accounts:delete"):
		if uid == "broken" {
			fail("INTERNAL_ERROR")
			return
		}
		if _, ok := f.users[uid]; !ok {
			fail("USER_NOT_FOUND")
			return
		}
		delete(f.users, uid)
		f.deleted = append(f.deleted, uid)
		io.WriteString(w, `{}`)
	default:
		w.WriteHeader(http.StatusNotFound)
	}
}

func emulator(t *testing.T) *fakeEmulator {
	f := &fakeEmulator{users: map[string]bool{}}
	srv := httptest.NewServer(f)
	t.Cleanup(srv.Close)
	t.Setenv("FIREBASE_AUTH_EMULATOR_HOST", strings.TrimPrefix(srv.URL, "http://"))
	return f
}

// idToken builds an unsigned ID token the emulator mode accepts.
func idToken(project, uid, provider string, claims map[string]any) string {
	now := time.Now().Unix()
	c := map[string]any{
		"iss": "https://securetoken.google.com/" + project, "aud": project, "sub": uid,
		"iat": now - 10, "exp": now + 3600, "auth_time": now - 10,
		"firebase": map[string]any{"sign_in_provider": provider},
	}
	for k, v := range claims {
		c[k] = v
	}
	h, _ := json.Marshal(map[string]string{"alg": "none", "typ": "JWT"})
	b, _ := json.Marshal(c)
	return base64.RawURLEncoding.EncodeToString(h) + "." + base64.RawURLEncoding.EncodeToString(b) + "."
}

func TestFirebaseVerify(t *testing.T) {
	em := emulator(t)
	ctx := context.Background()
	fb, err := NewFirebase(ctx, "proj", false)
	testutil.Must(t, err)
	for _, uid := range []string{"anon", "google", "google-unverified", "custom", "otp", "plain"} {
		em.users[uid] = false
	}
	cases := []struct {
		tok  string
		want store.Identity
	}{
		{idToken("proj", "anon", "anonymous", nil), store.Identity{FirebaseUID: "anon", Provider: "anonymous", Anonymous: true}},
		{idToken("proj", "google", "google.com", map[string]any{"email": "A@B.com", "email_verified": true, "name": "Ann", "picture": "https://p/x"}),
			store.Identity{FirebaseUID: "google", Provider: "google.com", Email: "a@b.com", Name: "Ann", Picture: "https://p/x"}},
		{idToken("proj", "google-unverified", "google.com", map[string]any{"email": "a@b.com"}),
			store.Identity{FirebaseUID: "google-unverified", Provider: "google.com"}},
		{idToken("proj", "custom", "custom", map[string]any{"email": "C@D.com"}),
			store.Identity{FirebaseUID: "custom", Provider: "custom", Email: "c@d.com"}},
		{idToken("proj", "otp", "custom", map[string]any{"st_provider": "email", "st_email": "E@F.com"}),
			store.Identity{FirebaseUID: "otp", Provider: "email", Email: "e@f.com"}},
		{idToken("proj", "plain", "password", map[string]any{"st_provider": "", "st_email": ""}),
			store.Identity{FirebaseUID: "plain", Provider: "password"}},
	}
	for _, c := range cases {
		got, err := fb.Verify(ctx, c.tok)
		if err != nil || got != c.want {
			t.Errorf("Verify: %+v %v, want %+v", got, err, c.want)
		}
	}
	// Wrong audience, garbage and a deleted user are all unauthenticated.
	for _, tok := range []string{idToken("other", "anon", "anonymous", nil), "garbage", idToken("proj", "gone", "anonymous", nil)} {
		if _, err := fb.Verify(ctx, tok); !errors.Is(err, ErrUnauthenticated) {
			t.Errorf("Verify(%.20s): %v", tok, err)
		}
	}
}

func TestFirebaseMintAndDelete(t *testing.T) {
	em := emulator(t)
	ctx := context.Background()
	ro, err := NewFirebase(ctx, "proj", false)
	testutil.Must(t, err)
	if ro.CanDeleteUsers() {
		t.Fatal("verify-only client can delete users")
	}
	if _, err := ro.CustomToken(ctx, "u"); err == nil {
		t.Fatal("verify-only client minted a token")
	}
	if _, err := ro.CustomTokenWithEmail(ctx, "u", "a@b.com"); err == nil {
		t.Fatal("verify-only client minted a token with email")
	}
	if err := ro.DeleteUser(ctx, "u"); err == nil {
		t.Fatal("verify-only client deleted a user")
	}

	fb, err := NewFirebase(ctx, "proj", true)
	testutil.Must(t, err)
	if !fb.CanDeleteUsers() {
		t.Fatal("CanDeleteUsers false with credentials")
	}
	claims := func(tok string) map[string]any {
		parts := strings.Split(tok, ".")
		b, _ := base64.RawURLEncoding.DecodeString(parts[1])
		var c map[string]any
		_ = json.Unmarshal(b, &c)
		return c
	}
	tok, err := fb.CustomToken(ctx, "u1")
	if err != nil || claims(tok)["uid"] != "u1" {
		t.Fatalf("CustomToken: %v %v", claims(tok), err)
	}
	tok, err = fb.CustomTokenWithEmail(ctx, "u2", "a@b.com")
	inner, _ := claims(tok)["claims"].(map[string]any)
	if err != nil || inner["st_provider"] != "email" || inner["st_email"] != "a@b.com" {
		t.Fatalf("CustomTokenWithEmail: %v %v", claims(tok), err)
	}

	em.users["u1"] = false
	testutil.Must(t, fb.DeleteUser(ctx, "u1"))
	testutil.Must(t, fb.DeleteUser(ctx, "u1")) // already gone: not an error
	if len(em.deleted) != 1 {
		t.Fatalf("deleted %v", em.deleted)
	}
	if err := fb.DeleteUser(ctx, "broken"); err == nil || !strings.Contains(err.Error(), "delete firebase user") {
		t.Fatalf("delete failure: %v", err)
	}
}

func TestNewFirebaseBadCredentials(t *testing.T) {
	p := t.TempDir() + "/sa.json"
	testutil.Must(t, os.WriteFile(p, []byte("{"), 0o600))
	t.Setenv("GOOGLE_APPLICATION_CREDENTIALS", p)
	if _, err := NewFirebase(context.Background(), "proj", true); err == nil || !strings.Contains(err.Error(), "firebase auth") {
		t.Fatalf("bad credentials: %v", err)
	}
}

func TestDevVerifierFallsThrough(t *testing.T) {
	em := emulator(t)
	em.users["real"] = false
	fb, err := NewFirebase(context.Background(), "proj", false)
	testutil.Must(t, err)
	id, err := DevVerifier{Next: fb}.Verify(context.Background(), idToken("proj", "real", "google.com", nil))
	if err != nil || id.FirebaseUID != "real" {
		t.Fatalf("fall-through: %+v %v", id, err)
	}
	if id, _ := (DevVerifier{}).Verify(context.Background(), "dev:anon-1"); id.FirebaseUID != "dev:anon-1" || !id.Anonymous || id.Provider != "anonymous" {
		t.Fatalf("dev anon: %+v", id)
	}
	if id, _ := (DevVerifier{}).Verify(context.Background(), "dev:bob"); id.Anonymous || id.Provider != "dev" {
		t.Fatalf("dev: %+v", id)
	}
	if _, err := (DevVerifier{}).Verify(context.Background(), "nope"); !errors.Is(err, ErrUnauthenticated) {
		t.Fatalf("no next: %v", err)
	}
}

// --- Apple -------------------------------------------------------------------------

func TestParseAppleKeyErrors(t *testing.T) {
	if _, err := ParseAppleKey(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: []byte("junk")})); err == nil || !strings.Contains(err.Error(), "apple key:") {
		t.Fatalf("junk: %v", err)
	}
	rk, err := rsa.GenerateKey(rand.Reader, 1024)
	testutil.Must(t, err)
	der, _ := x509.MarshalPKCS8PrivateKey(rk)
	if _, err := ParseAppleKey(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der})); err == nil || !strings.Contains(err.Error(), "not an EC key") {
		t.Fatalf("rsa: %v", err)
	}
	if _, err := ParseAppleKey([]byte("nope")); err == nil {
		t.Fatal("not PEM accepted")
	}
}

// roundTrip is an http.RoundTripper from a function.
type roundTrip func(*http.Request) (*http.Response, error)

func (f roundTrip) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func respond(status int, body string) *http.Response {
	return &http.Response{StatusCode: status, Body: io.NopCloser(strings.NewReader(body)), Header: http.Header{}}
}

type errBody struct{}

func (errBody) Read([]byte) (int, error) { return 0, errors.New("connection reset") }
func (errBody) Close() error             { return nil }

func TestAppleRevokeEdgeCases(t *testing.T) {
	k, _ := appleKey(t)
	ctx := context.Background()
	revoker := func(rt roundTrip) *AppleRevoker {
		return &AppleRevoker{TeamID: "T", KeyID: "K", ClientIDs: []string{"app"}, Key: k, HTTP: &http.Client{Transport: rt}}
	}
	var hints, urls []string
	rt := func(token, revoke *http.Response, revokeErr error) roundTrip {
		return func(r *http.Request) (*http.Response, error) {
			urls = append(urls, r.URL.String())
			_ = r.ParseForm()
			if r.URL.Path == "/auth/token" {
				return token, nil
			}
			hints = append(hints, r.PostForm.Get("token_type_hint"))
			return revoke, revokeErr
		}
	}
	// No refresh token: the access token is revoked; the default base URL is Apple's.
	if err := revoker(rt(respond(200, `{"access_token":"at"}`), respond(200, ""), nil)).RevokeCode(ctx, "c", ""); err != nil {
		t.Fatal(err)
	}
	if len(hints) != 1 || hints[0] != "access_token" || urls[0] != "https://appleid.apple.com/auth/token" {
		t.Fatalf("hints %v urls %v", hints, urls)
	}
	for _, c := range []struct {
		name string
		rt   roundTrip
		want string
	}{
		{"no token", rt(respond(200, `{}`), nil, nil), "no token in the answer"},
		{"exchange error", rt(respond(400, `{"error":"invalid_client"}`), nil, nil), "HTTP 400 invalid_client"},
		{"revoke refused", rt(respond(200, `{"refresh_token":"rt"}`), respond(400, `{"error":"invalid_request"}`), nil), "apple revoke: HTTP 400 invalid_request"},
		{"revoke down", rt(respond(200, `{"refresh_token":"rt"}`), nil, errors.New("dial")), "apple /auth/revoke: "},
		{"body cut", rt(&http.Response{StatusCode: 200, Body: errBody{}, Header: http.Header{}}, nil, nil), "connection reset"},
	} {
		if err := revoker(c.rt).RevokeCode(ctx, "c", ""); err == nil || !strings.Contains(err.Error(), c.want) {
			t.Errorf("%s: %v, want %q", c.name, err, c.want)
		}
	}
	// A base URL that is not a URL.
	a := revoker(nil)
	a.BaseURL = "http://bad host"
	if err := a.RevokeCode(ctx, "c", ""); err == nil {
		t.Fatal("bad base URL accepted")
	}
	// No HTTP client: the default one is used.
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/auth/token" {
			io.WriteString(w, `{"refresh_token":"rt"}`)
		}
	}))
	defer srv.Close()
	a = &AppleRevoker{ClientIDs: []string{"app"}, Key: k, BaseURL: srv.URL}
	testutil.Must(t, a.RevokeCode(ctx, "c", ""))
	// A key that cannot sign.
	bad := &ecdsa.PrivateKey{PublicKey: ecdsa.PublicKey{Curve: elliptic.P256(), X: big.NewInt(1), Y: big.NewInt(1)}, D: big.NewInt(0)}
	a = &AppleRevoker{ClientIDs: []string{"app"}, Key: bad, BaseURL: srv.URL}
	if err := a.RevokeCode(ctx, "c", ""); err == nil {
		t.Fatal("invalid key signed")
	}
	if err := (&AppleRevoker{}).RevokeCode(ctx, "c", ""); !errors.Is(err, ErrAppleClientUnknown) {
		t.Fatalf("no clients: %v", err)
	}
}

// --- OTP ----------------------------------------------------------------------------

type recMailer struct {
	mu    sync.Mutex
	codes map[string]string
	err   error
}

func (m *recMailer) SendCode(_ context.Context, to, code string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if m.codes == nil {
		m.codes = map[string]string{}
	}
	m.codes[to] = code
	return m.err
}

type fakeMinter struct{ uid string }

func (f *fakeMinter) CustomTokenWithEmail(_ context.Context, uid, email string) (string, error) {
	f.uid = uid
	return "tok:" + uid + ":" + email, nil
}

func newOTP(t *testing.T) (*OTP, *testutil.Env, *recMailer, *fakeMinter) {
	env := testutil.DB(t)
	m, mint := &recMailer{}, &fakeMinter{}
	return &OTP{Store: env.Store, Redis: env.Redis, Mailer: m, Minter: mint, Secret: []byte("s")}, env, m, mint
}

func TestOTPFlow(t *testing.T) {
	o, env, m, mint := newOTP(t)
	ctx := context.Background()
	if err := o.Request(ctx, "not an email", "1.1.1.1"); !errors.Is(err, ErrBadEmail) {
		t.Fatalf("bad email: %v", err)
	}
	if _, err := o.Verify(ctx, "nope", "1", "1.1.1.1"); !errors.Is(err, ErrBadEmail) {
		t.Fatalf("verify bad email: %v", err)
	}
	testutil.Must(t, o.Request(ctx, " New@Example.com ", "1.1.1.1"))
	code := m.codes["new@example.com"]
	if len(code) != 6 {
		t.Fatalf("code %q", code)
	}
	if _, err := o.Verify(ctx, "new@example.com", "xxxxxx", "1.1.1.1"); !errors.Is(err, ErrCodeInvalid) {
		t.Fatalf("wrong code: %v", err)
	}
	tok, err := o.Verify(ctx, "new@example.com", " "+code+" ", "1.1.1.1")
	if err != nil || !strings.HasPrefix(mint.uid, "email:") || tok != "tok:"+mint.uid+":new@example.com" {
		t.Fatalf("new account: %q %v", tok, err)
	}
	// An address that already has an account keeps its Firebase user.
	_, err = env.Pool.Exec(ctx, `INSERT INTO users (id, firebase_uid, email) VALUES (gen_random_uuid(), 'google-uid', 'old@example.com')`)
	testutil.Must(t, err)
	testutil.Must(t, o.Request(ctx, "old@example.com", "1.1.1.2"))
	if _, err := o.Verify(ctx, "old@example.com", m.codes["old@example.com"], "1.1.1.2"); err != nil || mint.uid != "google-uid" {
		t.Fatalf("existing account: %s %v", mint.uid, err)
	}
	// Sends are capped.
	for i := 0; i < otpSendsPerHourEmail; i++ {
		_ = o.Request(ctx, "cap@example.com", fmt.Sprintf("2.2.2.%d", i))
	}
	if err := o.Request(ctx, "cap@example.com", "2.2.2.9"); !errors.Is(err, ErrRateLimited) {
		t.Fatalf("cap: %v", err)
	}
	// Wrong guesses lock the address out.
	testutil.Must(t, o.Request(ctx, "lock@example.com", "3.3.3.3"))
	var lerr *LockedError
	for i := 0; i < otpEmailLockAt; i++ {
		_, err = o.Verify(ctx, "lock@example.com", "000000x", "3.3.3.3")
	}
	if !errors.Is(err, ErrCodeInvalid) {
		t.Fatalf("eighth guess: %v", err)
	}
	if _, err := o.Verify(ctx, "lock@example.com", "1", "3.3.3.3"); !errors.As(err, &lerr) || lerr.RetryAfter <= 0 {
		t.Fatalf("locked: %v", err)
	}
	if lerr.Error() != "too many wrong codes, try again in 15m0s" {
		t.Fatalf("message %q", lerr.Error())
	}
	if err := o.Request(ctx, "lock@example.com", "3.3.3.3"); !errors.As(err, &lerr) {
		t.Fatalf("request while locked: %v", err)
	}
	// Mailer failures reach the caller.
	m.err = errors.New("smtp down")
	if err := o.Request(ctx, "mail@example.com", "4.4.4.4"); err == nil || err.Error() != "smtp down" {
		t.Fatalf("mailer: %v", err)
	}
}

func TestOTPRedisFailures(t *testing.T) {
	ctx := context.Background()
	for _, c := range []struct {
		name   string
		hook   testutil.RedisHook
		verify bool
	}{
		{"lock check", testutil.FailRedis("pttl", "otp:lock:"), false},
		{"send counter", testutil.FailRedis("evalsha", "otp:rl:"), false},
		{"verify lock check", testutil.FailRedis("pttl", "otp:lock:"), true},
		{"failure counter", testutil.FailRedis("evalsha", "otp:fail:"), true},
		{"lock write", testutil.FailRedis("set", "otp:lock:"), true},
	} {
		t.Run(c.name, func(t *testing.T) {
			o, env, _, _ := newOTP(t)
			if c.name == "lock write" {
				// Seven wrong guesses already: the next one locks.
				testutil.Must(t, env.Redis.Set(ctx, "otp:fail:email:x@example.com", otpEmailLockAt-1, time.Hour).Err())
			}
			env.Redis.AddHook(c.hook)
			var err error
			if c.verify {
				_, err = o.Verify(ctx, "x@example.com", "123456", "5.5.5.5")
			} else {
				err = o.Request(ctx, "x@example.com", "5.5.5.5")
			}
			if !errors.Is(err, testutil.ErrRedisInjected) {
				t.Fatalf("got %v", err)
			}
		})
	}
}

func TestOTPStoreFailures(t *testing.T) {
	ctx := context.Background()
	o, env, m, _ := newOTP(t)
	testutil.Must(t, o.Request(ctx, "x@example.com", "6.6.6.6"))
	_, err := env.Pool.Exec(ctx, `ALTER TABLE users RENAME TO users_gone`)
	testutil.Must(t, err)
	if _, err := o.Verify(ctx, "x@example.com", m.codes["x@example.com"], "6.6.6.6"); err == nil || !strings.Contains(err.Error(), "users") {
		t.Fatalf("user lookup: %v", err)
	}
	_, err = env.Pool.Exec(ctx, `DROP TABLE email_otps`)
	testutil.Must(t, err)
	if err := o.Request(ctx, "y@example.com", "6.6.6.6"); err == nil {
		t.Fatal("save without table")
	}
	if _, err := o.Verify(ctx, "y@example.com", "123456", "6.6.6.6"); err == nil {
		t.Fatal("check without table")
	}
}

// --- Mailers ------------------------------------------------------------------------

func TestLogMailer(t *testing.T) {
	var b strings.Builder
	err := LogMailer{Log: slog.New(slog.NewTextHandler(&b, nil))}.SendCode(context.Background(), "a@b.com", "123456")
	if err != nil || !strings.Contains(b.String(), "code=123456") || !strings.Contains(b.String(), "to=a@b.com") {
		t.Fatalf("log: %q %v", b.String(), err)
	}
}

// fakeSMTP is a minimal SMTP server (AUTH PLAIN, no TLS) that records one message.
type fakeSMTP struct {
	ln   net.Listener
	mu   sync.Mutex
	auth string
	from string
	rcpt string
	data string
	done chan struct{}
}

func startSMTP(t *testing.T) *fakeSMTP {
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	testutil.Must(t, err)
	s := &fakeSMTP{ln: ln, done: make(chan struct{})}
	t.Cleanup(func() { ln.Close() })
	go s.serve()
	return s
}

func (s *fakeSMTP) serve() {
	conn, err := s.ln.Accept()
	if err != nil {
		return
	}
	defer conn.Close()
	defer close(s.done)
	r := bufio.NewReader(conn)
	say := func(l string) { fmt.Fprint(conn, l+"\r\n") }
	say("220 fake ESMTP")
	for {
		line, err := r.ReadString('\n')
		if err != nil {
			return
		}
		line = strings.TrimRight(line, "\r\n")
		cmd := strings.ToUpper(strings.SplitN(line, " ", 2)[0])
		s.mu.Lock()
		switch cmd {
		case "EHLO", "HELO":
			say("250-fake")
			say("250 AUTH PLAIN")
		case "AUTH":
			s.auth = line
			say("235 ok")
		case "MAIL":
			s.from = line
			say("250 ok")
		case "RCPT":
			s.rcpt = line
			say("250 ok")
		case "DATA":
			say("354 go on")
			var b strings.Builder
			for {
				l, err := r.ReadString('\n')
				if err != nil || l == ".\r\n" {
					break
				}
				b.WriteString(l)
			}
			s.data = b.String()
			say("250 queued")
		case "QUIT":
			say("221 bye")
			s.mu.Unlock()
			return
		default:
			say("250 ok")
		}
		s.mu.Unlock()
	}
}

func TestSMTPMailer(t *testing.T) {
	s := startSMTP(t)
	port := s.ln.Addr().(*net.TCPAddr).Port
	m := SMTPMailer{Host: "127.0.0.1", Port: port, User: "u", Password: "p", From: "Solo Tube <no-reply@solotube.test>"}
	testutil.Must(t, m.SendCode(context.Background(), "a@b.com", "654321"))
	<-s.done
	s.mu.Lock()
	defer s.mu.Unlock()
	if !strings.HasPrefix(s.auth, "AUTH PLAIN") || !strings.Contains(s.from, "<no-reply@solotube.test>") || !strings.Contains(s.rcpt, "<a@b.com>") {
		t.Fatalf("envelope: %q %q %q", s.auth, s.from, s.rcpt)
	}
	if !strings.Contains(s.data, "Subject: 654321 is your Solo Tube code") || !strings.Contains(s.data, "To: a@b.com") {
		t.Fatalf("data: %q", s.data)
	}
	if err := (SMTPMailer{From: "not an address"}).SendCode(context.Background(), "a@b.com", "1"); err == nil {
		t.Fatal("bad From accepted")
	}
}
