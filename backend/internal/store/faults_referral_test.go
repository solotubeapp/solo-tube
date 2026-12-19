package store_test

import (
	"context"
	"encoding/json"
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgconn"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/testutil"
)

// uniqueDB makes every row statement containing marker fail with a unique violation
// (as if each random id collided with an existing one).
type uniqueDB struct {
	store.DB
	marker string
	n      int
}

func (d *uniqueDB) QueryRow(ctx context.Context, sql string, args ...any) pgx.Row {
	if strings.Contains(sql, d.marker) {
		d.n++
		return pgErrRow{&pgconn.PgError{Code: "23505", Message: "duplicate key"}}
	}
	return d.DB.QueryRow(ctx, sql, args...)
}

type pgErrRow struct{ err error }

func (r pgErrRow) Scan(...any) error { return r.err }

func TestLinkStatementFailures(t *testing.T) {
	env := faultEnv(t)
	u := newUser(t, env, false)
	target := json.RawMessage(`{"video_id":"vid00000001"}`)
	eachFailure(t, env, func(st *store.Store) error {
		_, err := st.CreateShortLink(bg, u, "video", target, "v:1", store.LinkPreview{Title: "T"})
		return err
	})
	// Every id collides.
	db := &uniqueDB{DB: env.Pool, marker: "INSERT INTO short_links"}
	if _, err := env.Store.WithDB(db).CreateShortLink(bg, u, "video", target, "v:2", store.LinkPreview{}); err == nil || db.n != 5 ||
		!strings.Contains(err.Error(), "could not allocate") {
		t.Fatalf("collisions: %d tries, %v", db.n, err)
	}
	// A stored preview that is not an object.
	env.Exec(`UPDATE short_links SET preview = '"text"' WHERE target_key = 'v:1'`)
	if _, err := env.Store.CreateShortLink(bg, u, "video", target, "v:1", store.LinkPreview{}); err == nil {
		t.Fatal("broken preview accepted")
	}
	testutil.Must(t, env.Store.AddLinkClicks(bg, nil, nil))
	testutil.Must(t, env.Store.AddInviteClicks(bg, nil, nil))
	if id := store.NewShortLinkID(); len(id) != store.ShortLinkIDLen {
		t.Fatalf("id %q", id)
	}
}

func TestReferralStatementFailures(t *testing.T) {
	env := faultEnv(t)
	now := time.Now()
	codeOf := func(u uuid.UUID) string {
		rc, err := env.Store.EnsureReferralCode(bg, u)
		testutil.Must(t, err)
		return rc.Code
	}
	t.Run("EnsureReferralCode", func(t *testing.T) {
		u := newUser(t, env, false)
		eachFailure(t, env, func(st *store.Store) error { _, err := st.EnsureReferralCode(bg, u); return err })
		if _, err := env.Store.EnsureReferralCode(bg, newUser(t, env, true)); !errors.Is(err, store.ErrInviteSignIn) {
			t.Fatalf("guest: %v", err)
		}
		db := &uniqueDB{DB: env.Pool, marker: "INSERT INTO referral_codes"}
		if _, err := env.Store.WithDB(db).EnsureReferralCode(bg, newUser(t, env, false)); err == nil || db.n != 8 {
			t.Fatalf("collisions: %d tries, %v", db.n, err)
		}
	})
	t.Run("RedeemInvite", func(t *testing.T) {
		inviter, invitee := newUser(t, env, false), newUser(t, env, false)
		code := codeOf(inviter)
		eachFailure(t, env, func(st *store.Store) error {
			_, _, err := st.RedeemInvite(bg, invitee, code, "dev-a", "", now)
			return err
		})
		// A retry of the same claim (no IP): the stored claim, nothing granted.
		eachFailure(t, env, func(st *store.Store) error {
			red, already, err := st.RedeemInvite(bg, invitee, code, "dev-a", "", now)
			if err == nil && (!already || red.Code != code) {
				t.Errorf("retry: %+v %v", red, already)
			}
			return err
		})
		if _, _, err := env.Store.RedeemInvite(bg, invitee, codeOf(newUser(t, env, false)), "dev-a", "", now); !errors.Is(err, store.ErrInviteRedeemed) {
			t.Fatalf("second code: %v", err)
		}
		if _, _, err := env.Store.RedeemInvite(bg, uuid.New(), code, "dev-x", "", now); !errors.Is(err, store.ErrNotFound) {
			t.Fatalf("unknown invitee: %v", err)
		}
		if _, _, err := env.Store.RedeemInvite(bg, newUser(t, env, true), code, "dev-y", "", now); !errors.Is(err, store.ErrInviteSignIn) {
			t.Fatalf("guest invitee: %v", err)
		}
	})
	t.Run("RedeemInvite races", func(t *testing.T) {
		// The inviter deletes their account between the code lookup and the row locks.
		inviter, invitee := newUser(t, env, false), newUser(t, env, false)
		code := codeOf(inviter)
		hook := once("FOR UPDATE", func() { env.Exec(`UPDATE users SET deleted_at = now() WHERE id = $1`, inviter) })
		if _, _, err := env.Store.WithDB(faultDB{DB: env.Pool, f: &fault{hook: hook}}).RedeemInvite(bg, invitee, code, "dev-b", "", now); !errors.Is(err, store.ErrInviteUnknown) {
			t.Fatalf("inviter gone: %v", err)
		}
		// Another account claims with the same device just before the insert.
		inviter, invitee = newUser(t, env, false), newUser(t, env, false)
		code = codeOf(inviter)
		// (The staged claim references rows this transaction has not locked.)
		other, otherCode := newUser(t, env, false), codeOf(newUser(t, env, false))
		hook = once("INSERT INTO referral_redemptions", func() {
			env.Exec(`INSERT INTO referral_redemptions (invitee_id, code, device_id, invitee_bonus, inviter_bonus, created_at)
				VALUES ($1, $2, 'dev-c', 0, 0, now())`, other, otherCode)
		})
		if _, _, err := env.Store.WithDB(faultDB{DB: env.Pool, f: &fault{hook: hook}}).RedeemInvite(bg, invitee, code, "dev-c", "", now); !errors.Is(err, store.ErrInviteDeviceUsed) {
			t.Fatalf("device race: %v", err)
		}
	})
	t.Run("ReleaseReferralRewards", func(t *testing.T) {
		inviter, invitee := newUser(t, env, false), newUser(t, env, false)
		_, _, err := env.Store.RedeemInvite(bg, invitee, codeOf(inviter), "dev-d", "9.9.9.9", now)
		testutil.Must(t, err)
		testutil.Must(t, env.Store.AddWatchTime(bg, invitee, now, store.ReferralActiveWatchSec))
		eachFailure(t, env, func(st *store.Store) error { _, _, err := st.ReleaseReferralRewards(bg, &inviter, now, 10); return err })
		// A lapsed reward.
		inviter, invitee = newUser(t, env, false), newUser(t, env, false)
		_, _, err = env.Store.RedeemInvite(bg, invitee, codeOf(inviter), "dev-e", "", now)
		testutil.Must(t, err)
		later := now.Add(store.ReferralPendingFor + time.Hour)
		eachFailure(t, env, func(st *store.Store) error {
			_, _, err := st.ReleaseReferralRewards(bg, &inviter, later, 10)
			return err
		})
		// The inviter deleted their account: the reward is settled with nobody to pay.
		inviter, invitee = newUser(t, env, false), newUser(t, env, false)
		_, _, err = env.Store.RedeemInvite(bg, invitee, codeOf(inviter), "dev-f", "", now)
		testutil.Must(t, err)
		testutil.Must(t, env.Store.AddWatchTime(bg, invitee, now, store.ReferralActiveWatchSec))
		env.Exec(`DELETE FROM users WHERE id = $1`, inviter)
		if paid, expired, err := env.Store.ReleaseReferralRewards(bg, nil, now, 10); paid != 1 || expired != 0 || err != nil {
			t.Fatalf("orphan: paid %d expired %d %v", paid, expired, err)
		}
		// Settled meanwhile by another run.
		inviter, invitee = newUser(t, env, false), newUser(t, env, false)
		_, _, err = env.Store.RedeemInvite(bg, invitee, codeOf(inviter), "dev-g", "", now)
		testutil.Must(t, err)
		testutil.Must(t, env.Store.AddWatchTime(bg, invitee, now, store.ReferralActiveWatchSec))
		hook := once("UPDATE referral_redemptions", func() {
			env.Exec(`UPDATE referral_redemptions SET inviter_paid_at = now() WHERE inviter_id = $1`, inviter)
		})
		if paid, _, err := env.Store.WithDB(faultDB{DB: env.Pool, f: &fault{hook: hook}}).ReleaseReferralRewards(bg, &inviter, now, 10); paid != 0 || err != nil {
			t.Fatalf("settled meanwhile: paid %d %v", paid, err)
		}
	})
}
