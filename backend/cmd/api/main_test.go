package main

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/app"
	"github.com/solotubeapp/solo-tube/backend/internal/testutil"
)

func writeTemp(t *testing.T, name string, data []byte) string {
	p := filepath.Join(t.TempDir(), name)
	testutil.Must(t, os.WriteFile(p, data, 0o600))
	return p
}

func pkcs8PEM(t *testing.T, key any) []byte {
	der, err := x509.MarshalPKCS8PrivateKey(key)
	testutil.Must(t, err)
	return pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der})
}

// serviceAccount writes Google service-account credentials with a fresh key (never used
// to call Google: the clients are built lazily).
func serviceAccount(t *testing.T) string {
	k, err := rsa.GenerateKey(rand.Reader, 2048)
	testutil.Must(t, err)
	b, _ := json.Marshal(map[string]string{
		"type": "service_account", "project_id": "p", "private_key_id": "k", "private_key": string(pkcs8PEM(t, k)),
		"client_email": "api@p.iam.gserviceaccount.com", "client_id": "1", "token_uri": "https://oauth2.googleapis.com/token",
	})
	return writeTemp(t, "sa.json", b)
}

func freeAddr(t *testing.T) string {
	l, err := net.Listen("tcp", "127.0.0.1:0")
	testutil.Must(t, err)
	defer l.Close()
	return l.Addr().String()
}

func baseEnv(t *testing.T) string {
	env := testutil.DB(t)
	addr := freeAddr(t)
	for k, v := range map[string]string{
		"APP_ENV": "dev", "DATABASE_URL": env.DBURL, "REDIS_URL": env.RedisURL, "FIREBASE_PROJECT_ID": "solo-test",
		"HTTP_ADDR": addr, "AUTH_DEV_BYPASS": "true", "GOOGLE_APPLICATION_CREDENTIALS": "", "APPLE_SIGNIN_KEY_ID": "",
		"YOUTUBE_API_KEY": "", "SMTP_HOST": "",
	} {
		t.Setenv(k, v)
	}
	return addr
}

// serve runs the API until it answers /healthz, then stops it and returns run's result.
func serve(t *testing.T, addr string, check func()) error {
	t.Helper()
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- run(ctx) }()
	deadline := time.Now().Add(10 * time.Second)
	for {
		select {
		case err := <-done:
			cancel()
			return err
		default:
		}
		if resp, err := http.Get("http://" + addr + "/healthz"); err == nil {
			resp.Body.Close()
			if resp.StatusCode == 200 {
				break
			}
		}
		if time.Now().After(deadline) {
			cancel()
			t.Fatal("API did not start")
		}
		time.Sleep(20 * time.Millisecond)
	}
	if check != nil {
		check()
	}
	cancel()
	return <-done
}

func TestRunServesAndStops(t *testing.T) {
	addr := baseEnv(t)
	err := serve(t, addr, func() {
		req, _ := http.NewRequest("GET", "http://"+addr+"/v1/me", nil)
		req.Header.Set("Authorization", "Bearer dev:runner")
		resp, err := http.DefaultClient.Do(req)
		testutil.Must(t, err)
		resp.Body.Close()
		if resp.StatusCode != 200 {
			t.Errorf("dev token: %d", resp.StatusCode)
		}
	})
	if err != nil {
		t.Fatal(err)
	}
}

// With service-account credentials: account deletion, Sign in with Apple revocation,
// channel vetting and email codes are wired.
func TestRunWithCredentials(t *testing.T) {
	for _, smtp := range []string{"", "smtp.example.com"} {
		t.Run("smtp="+smtp, func(t *testing.T) {
			addr := baseEnv(t)
			k, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
			testutil.Must(t, err)
			t.Setenv("GOOGLE_APPLICATION_CREDENTIALS", serviceAccount(t))
			t.Setenv("APPLE_SIGNIN_KEY_ID", "KEY1")
			t.Setenv("APPLE_TEAM_ID", "TEAM1")
			t.Setenv("APPLE_SIGNIN_KEY_FILE", writeTemp(t, "apple.p8", pkcs8PEM(t, k)))
			t.Setenv("YOUTUBE_API_KEY", "yt-key")
			t.Setenv("SMTP_HOST", smtp)
			if err := serve(t, addr, nil); err != nil {
				t.Fatal(err)
			}
		})
	}
}

// Outside dev without SMTP there is no mailer: email codes stay off.
func TestRunWithoutMailerOutsideDev(t *testing.T) {
	addr := baseEnv(t)
	t.Setenv("GOOGLE_APPLICATION_CREDENTIALS", serviceAccount(t))
	orig := openDeps
	t.Cleanup(func() { openDeps = orig })
	openDeps = func(ctx context.Context, name string, migrate bool) (*app.Deps, error) {
		d, err := orig(ctx, name, migrate)
		if err == nil {
			d.Cfg.Env = "prod"
		}
		return d, err
	}
	if err := serve(t, addr, nil); err != nil {
		t.Fatal(err)
	}
}

func TestRunFailures(t *testing.T) {
	for _, c := range []struct {
		name string
		env  func(t *testing.T) map[string]string
		want string
	}{
		{"startup", func(*testing.T) map[string]string { return map[string]string{"DATABASE_URL": "::bad"} }, "startup"},
		{"firebase", func(t *testing.T) map[string]string {
			return map[string]string{"GOOGLE_APPLICATION_CREDENTIALS": writeTemp(t, "sa.json", []byte("{"))}
		}, "firebase"},
		{"iap", func(t *testing.T) map[string]string {
			return map[string]string{"GOOGLE_PLAY_PACKAGE": "com.x", "GOOGLE_PLAY_CREDENTIALS": writeTemp(t, "bad.json", []byte("{"))}
		}, "in-app purchase"},
		{"apple key missing", func(t *testing.T) map[string]string {
			return map[string]string{"APPLE_SIGNIN_KEY_ID": "K", "APPLE_TEAM_ID": "T", "APPLE_SIGNIN_KEY_FILE": filepath.Join(t.TempDir(), "none.p8")}
		}, "APPLE_SIGNIN_KEY_FILE"},
		{"apple key bad", func(t *testing.T) map[string]string {
			return map[string]string{"APPLE_SIGNIN_KEY_ID": "K", "APPLE_TEAM_ID": "T", "APPLE_SIGNIN_KEY_FILE": writeTemp(t, "bad.p8", []byte("x"))}
		}, "APPLE_SIGNIN_KEY_FILE"},
		{"address in use", func(t *testing.T) map[string]string {
			l, err := net.Listen("tcp", "127.0.0.1:0")
			testutil.Must(t, err)
			t.Cleanup(func() { l.Close() })
			return map[string]string{"HTTP_ADDR": l.Addr().String()}
		}, "http server"},
	} {
		t.Run(c.name, func(t *testing.T) {
			baseEnv(t)
			for k, v := range c.env(t) {
				t.Setenv(k, v)
			}
			ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
			defer cancel()
			if err := run(ctx); err == nil || !strings.Contains(err.Error(), c.want) {
				t.Fatalf("got %v, want %q", err, c.want)
			}
		})
	}
}

func TestMainExitCodes(t *testing.T) {
	baseEnv(t)
	code := -1
	exit = func(c int) { code = c }
	t.Cleanup(func() { exit = os.Exit })
	t.Setenv("DATABASE_URL", "::bad")
	main()
	if code != 1 {
		t.Fatalf("main exit = %d, want 1", code)
	}
	baseEnv(t)
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan int, 1)
	go func() { done <- start(ctx) }()
	time.Sleep(300 * time.Millisecond)
	cancel()
	if c := <-done; c != 0 {
		t.Fatalf("start = %d", c)
	}
}
