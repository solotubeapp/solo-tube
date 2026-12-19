// Command api serves the public JSON API.
package main

import (
	"context"
	"crypto/sha256"
	"fmt"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/app"
	"github.com/solotubeapp/solo-tube/backend/internal/auth"
	"github.com/solotubeapp/solo-tube/backend/internal/feed"
	"github.com/solotubeapp/solo-tube/backend/internal/httpapi"
)

// exit is os.Exit; tests replace it.
var exit = os.Exit

func main() { exit(start(context.Background())) }

// start runs until SIGINT/SIGTERM (or parent ends) and returns the exit code.
func start(parent context.Context) int {
	ctx, stop := signal.NotifyContext(parent, syscall.SIGINT, syscall.SIGTERM)
	defer stop()
	if err := run(ctx); err != nil {
		app.NewLogger("api").Error("api stopped", "err", err)
		return 1
	}
	return 0
}

// openDeps opens the shared dependencies (a variable so tests can wrap it).
var openDeps = app.Open

// run serves the API until ctx is cancelled (nil) or something fails (the error).
func run(ctx context.Context) error {
	d, err := openDeps(ctx, "api", os.Getenv("MIGRATE_ON_START") != "false")
	if err != nil {
		return fmt.Errorf("startup: %w", err)
	}
	defer d.Close()
	log := d.Log

	// Custom tokens (email sign-in) need service-account credentials; verification does not.
	withCreds := os.Getenv("GOOGLE_APPLICATION_CREDENTIALS") != ""
	fb, err := auth.NewFirebase(ctx, d.Cfg.FirebaseProjectID, withCreds)
	if err != nil {
		return fmt.Errorf("firebase: %w", err)
	}
	var verifier auth.Verifier = fb
	if d.Cfg.Env == "dev" && d.Cfg.AuthDevBypass {
		log.Warn("AUTH_DEV_BYPASS on: accepting 'dev:<uid>' tokens (dev only)")
		verifier = auth.DevVerifier{Next: fb}
	}

	stores, err := app.IAP(ctx, d.Cfg, log)
	if err != nil {
		return fmt.Errorf("in-app purchase setup: %w", err)
	}
	srv := &httpapi.Server{
		Cfg: d.Cfg, Store: d.Store, Redis: d.Redis, Verifier: verifier, Log: log,
		Feed: &feed.Service{Store: d.Store, Redis: d.Redis, RecLogSample: d.Cfg.RecLogSample, CacheTTL: d.Cfg.FeedCacheTTL}, Dict: d.Dict, Pipeline: d.Pipeline,
		Explain: d.Explain,
		Notify:  d.Notify,
		IAP:     stores,
	}
	// Account deletion (DELETE /v1/me): the Firebase user goes too when credentials are
	// set, and Sign in with Apple tokens are revoked when its key is configured.
	if withCreds {
		srv.Accounts = fb
	} else {
		log.Warn("GOOGLE_APPLICATION_CREDENTIALS not set: account deletion leaves the Firebase user")
	}
	if d.Cfg.AppleSignInKeyID != "" {
		pemData, err := os.ReadFile(d.Cfg.AppleSignInKeyFile)
		if err != nil {
			return fmt.Errorf("APPLE_SIGNIN_KEY_FILE: %w", err)
		}
		key, err := auth.ParseAppleKey(pemData)
		if err != nil {
			return fmt.Errorf("APPLE_SIGNIN_KEY_FILE: %w", err)
		}
		srv.AppleRevoke = &auth.AppleRevoker{TeamID: d.Cfg.AppleTeamID, KeyID: d.Cfg.AppleSignInKeyID,
			ClientIDs: d.Cfg.AppleSignInClientIDs, Key: key}
		log.Info("Sign in with Apple revocation on", "clients", d.Cfg.AppleSignInClientIDs)
	}
	if d.Cfg.YouTubeAPIKey != "" {
		srv.Vetter = d.Pipeline.YT // channel vote: resolve + vet suggestions (wave 3)
	}
	if withCreds {
		var mailer auth.Mailer = auth.LogMailer{Log: log}
		if d.Cfg.SMTPHost != "" {
			mailer = auth.SMTPMailer{Host: d.Cfg.SMTPHost, Port: d.Cfg.SMTPPort, User: d.Cfg.SMTPUser, Password: d.Cfg.SMTPPassword, From: d.Cfg.MailFrom}
		} else if d.Cfg.Env != "dev" {
			mailer = nil
		}
		if mailer != nil {
			secret := sha256.Sum256([]byte(os.Getenv("OTP_SECRET") + d.Cfg.FirebaseProjectID))
			srv.OTP = &auth.OTP{Store: d.Store, Redis: d.Redis, Mailer: mailer, Minter: fb, Secret: secret[:]}
		}
	}

	hs := &http.Server{
		Addr: d.Cfg.HTTPAddr, Handler: srv.Router(),
		ReadHeaderTimeout: 10 * time.Second, ReadTimeout: 60 * time.Second, WriteTimeout: 60 * time.Second,
		IdleTimeout: 120 * time.Second, MaxHeaderBytes: 64 << 10,
	}
	served := make(chan error, 1)
	go func() {
		log.Info("listening", "addr", d.Cfg.HTTPAddr, "env", d.Cfg.Env)
		served <- hs.ListenAndServe()
	}()
	select {
	case err := <-served: // never http.ErrServerClosed: only Shutdown below closes it
		return fmt.Errorf("http server: %w", err)
	case <-ctx.Done():
	}
	shutdown, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	_ = hs.Shutdown(shutdown)
	log.Info("stopped")
	return nil
}
