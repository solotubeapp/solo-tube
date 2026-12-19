package app

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"io"
	"log/slog"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/hibiken/asynq"

	"github.com/solotubeapp/solo-tube/backend/internal/config"
	"github.com/solotubeapp/solo-tube/backend/internal/testutil"
)

func setEnv(t *testing.T, env *testutil.Env) {
	t.Setenv("APP_ENV", "dev")
	t.Setenv("DATABASE_URL", env.DBURL)
	t.Setenv("REDIS_URL", env.RedisURL)
}

func TestOpenWiresServices(t *testing.T) {
	env := testutil.DB(t)
	setEnv(t, env)
	t.Setenv("PUBLIC_BASE_URL", "https://api.example.com")
	t.Setenv("WEBSUB_SECRET", strings.Repeat("s", 32))
	t.Setenv("LOG_LEVEL", "debug")
	d, err := Open(context.Background(), "test", true)
	testutil.Must(t, err)
	defer d.Close()
	if d.Notify.Cfg.CallbackURL != "https://api.example.com/webhooks/youtube/websub" || string(d.Notify.Cfg.Secret) != strings.Repeat("s", 32) {
		t.Fatalf("websub config %+v", d.Notify.Cfg)
	}
	if !d.Log.Enabled(context.Background(), slog.LevelDebug) {
		t.Fatal("LOG_LEVEL=debug not applied")
	}
	// A video becoming ready queues the followers' fan-out.
	d.Pipeline.OnReady(context.Background(), "vid00000001")
	ins := asynq.NewInspector(d.RedisOpt)
	defer ins.Close()
	found := false
	for _, q := range []string{"critical", "default", "low"} {
		ts, _ := ins.ListPendingTasks(q)
		for _, tk := range ts {
			if strings.Contains(string(tk.Payload), "vid00000001") {
				found = true
			}
		}
	}
	if !found {
		t.Fatal("OnReady did not enqueue the fan-out")
	}
	// With the queue closed the failure is only logged.
	d.Queue.Close()
	d.Pipeline.OnReady(context.Background(), "vid00000002")
	d.Queue = asynq.NewClient(d.RedisOpt)
}

func TestOpenFailures(t *testing.T) {
	env := testutil.DB(t)
	ctx := context.Background()
	cases := []struct {
		name string
		env  map[string]string
		want string
	}{
		{"bad config", map[string]string{"REC_LOG_SAMPLE": "2"}, "REC_LOG_SAMPLE"},
		{"migrate", map[string]string{"DATABASE_URL": "postgres://nobody@127.0.0.1:1/x?sslmode=disable&connect_timeout=1"}, "migrate"},
		{"redis url", map[string]string{"REDIS_URL": "nope://x"}, "parse redis url"},
		{"redis down", map[string]string{"REDIS_URL": "redis://127.0.0.1:1/0"}, "redis"},
		// go-redis reads an empty path as database 0, asynq insists on a number.
		{"queue url", map[string]string{"REDIS_URL": "%REDIS_HOST%/"}, "database number"},
	}
	for _, c := range cases {
		t.Run(c.name, func(t *testing.T) {
			setEnv(t, env)
			for k, v := range c.env {
				u, _ := url.Parse(env.RedisURL)
				t.Setenv(k, strings.ReplaceAll(v, "%REDIS_HOST%", "redis://"+u.Host))
			}
			_, err := Open(ctx, "test", c.name == "migrate")
			if err == nil || !strings.Contains(err.Error(), c.want) {
				t.Fatalf("error %v, want %q", err, c.want)
			}
		})
	}
	// Without migrating, an unreachable database fails on open.
	setEnv(t, env)
	t.Setenv("DATABASE_URL", "postgres://nobody@127.0.0.1:1/x?sslmode=disable&connect_timeout=1")
	if _, err := Open(ctx, "test", false); err == nil {
		t.Fatal("unreachable database accepted")
	}
}

func writeTemp(t *testing.T, name string, data []byte) string {
	p := filepath.Join(t.TempDir(), name)
	testutil.Must(t, os.WriteFile(p, data, 0o600))
	return p
}

func ecPEM(t *testing.T) []byte {
	k, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	testutil.Must(t, err)
	der, err := x509.MarshalPKCS8PrivateKey(k)
	testutil.Must(t, err)
	return pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der})
}

func serviceAccount(t *testing.T) string {
	k, err := rsa.GenerateKey(rand.Reader, 2048)
	testutil.Must(t, err)
	der, err := x509.MarshalPKCS8PrivateKey(k)
	testutil.Must(t, err)
	b, _ := json.Marshal(map[string]string{
		"type": "service_account", "project_id": "p", "private_key_id": "k",
		"private_key":  string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der})),
		"client_email": "play@p.iam.gserviceaccount.com", "client_id": "1", "token_uri": "https://oauth2.googleapis.com/token",
	})
	return writeTemp(t, "sa.json", b)
}

func TestIAPStores(t *testing.T) {
	ctx := context.Background()
	log := slog.New(slog.NewTextHandler(io.Discard, nil))
	// Nothing configured: purchases off.
	out, err := IAP(ctx, config.Config{}, log)
	if err != nil || out.Apple != nil || out.AppStore != nil || out.Play != nil || out.Push != nil {
		t.Fatalf("empty config: %+v %v", out, err)
	}
	// App Store verification only, then with the server API key.
	out, err = IAP(ctx, config.Config{AppleBundleID: "com.x"}, log)
	if err != nil || out.Apple == nil || out.AppStore != nil {
		t.Fatalf("apple: %+v %v", out, err)
	}
	cfg := config.Config{AppleBundleID: "com.x", AppleIAPKeyID: "K", AppleIAPIssuerID: "I", AppleIAPKeyFile: writeTemp(t, "k.p8", ecPEM(t))}
	out, err = IAP(ctx, cfg, log)
	if err != nil || out.AppStore == nil || out.AppStore.KeyID != "K" {
		t.Fatalf("app store api: %+v %v", out, err)
	}
	cfg.AppleIAPKeyFile = filepath.Join(t.TempDir(), "missing.p8")
	if _, err := IAP(ctx, cfg, log); err == nil || !strings.Contains(err.Error(), "APPLE_IAP_KEY_FILE") {
		t.Fatalf("missing key: %v", err)
	}
	cfg.AppleIAPKeyFile = writeTemp(t, "bad.p8", []byte("not pem"))
	if _, err := IAP(ctx, cfg, log); err == nil {
		t.Fatal("bad key accepted")
	}
	// Google Play with and without RTDN push authentication.
	sa := serviceAccount(t)
	out, err = IAP(ctx, config.Config{GooglePlayPackage: "com.x", GooglePlayCredentials: sa}, log)
	if err != nil || out.Play == nil || out.Push != nil {
		t.Fatalf("play: %+v %v", out, err)
	}
	out, err = IAP(ctx, config.Config{GooglePlayPackage: "com.x", GooglePlayCredentials: sa, GoogleRTDNAudience: "aud", GoogleRTDNEmail: "e@x"}, log)
	if err != nil || out.Push == nil || out.Push.Audience != "aud" {
		t.Fatalf("play rtdn: %+v %v", out, err)
	}
	if _, err := IAP(ctx, config.Config{GooglePlayPackage: "com.x", GooglePlayCredentials: writeTemp(t, "bad.json", []byte("{"))}, log); err == nil {
		t.Fatal("bad credentials accepted")
	}
}

func TestNewLoggerLevels(t *testing.T) {
	t.Setenv("LOG_LEVEL", "")
	if NewLogger("x").Enabled(context.Background(), slog.LevelDebug) {
		t.Fatal("debug on by default")
	}
}
