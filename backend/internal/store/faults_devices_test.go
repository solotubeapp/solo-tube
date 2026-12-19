package store_test

import (
	"errors"
	"fmt"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
	"github.com/solotubeapp/solo-tube/backend/internal/testutil"
)

func premiumUser(t *testing.T, env *testutil.Env) uuid.UUID {
	u := newUser(t, env, false)
	env.Exec(`UPDATE users SET premium_until = now() + interval '30 days' WHERE id = $1`, u)
	return u
}

// once runs fn the first time a statement containing marker is about to run.
func once(marker string, fn func()) func(string) {
	var o sync.Once
	return func(sql string) {
		if strings.Contains(sql, marker) {
			o.Do(fn)
		}
	}
}

func TestDeviceStatementFailures(t *testing.T) {
	env := faultEnv(t)
	now := time.Now()
	t.Run("DeviceAccess claims a slot", func(t *testing.T) {
		u := premiumUser(t, env)
		eachFailure(t, env, func(st *store.Store) error {
			a, err := st.DeviceAccess(bg, u, "phone", now)
			if err == nil && (a.Device != store.DeviceOK || !a.Premium) {
				t.Errorf("access %+v", a)
			}
			return err
		})
		// The device holds its slot already: claiming again changes nothing.
		testutil.Must(t, env.Store.ClaimDevice(bg, u, "phone"))
	})
	t.Run("DeviceAccess loses a race for the last slot", func(t *testing.T) {
		u := premiumUser(t, env)
		hook := once("FOR UPDATE", func() {
			for i := range store.MaxPremiumDevices {
				env.Exec(`INSERT INTO user_devices (user_id, device_id, premium_at) VALUES ($1, $2, now())`, u, fmt.Sprintf("other-%d", i))
			}
		})
		st := env.Store.WithDB(faultDB{DB: env.Pool, f: &fault{hook: hook}})
		a, err := st.DeviceAccess(bg, u, "late", now)
		if err != nil || a.Device != store.DeviceLimit || a.Premium {
			t.Fatalf("access %+v %v", a, err)
		}
	})
	t.Run("DeviceAccess for a device removed meanwhile", func(t *testing.T) {
		u := premiumUser(t, env)
		hook := once("FOR UPDATE", func() {
			env.Exec(`INSERT INTO user_devices (user_id, device_id, premium_removed_reason) VALUES ($1, 'gone', 'user')`, u)
		})
		a, err := env.Store.WithDB(faultDB{DB: env.Pool, f: &fault{hook: hook}}).DeviceAccess(bg, u, "gone", now)
		if err != nil || a.Device != store.DeviceLimit {
			t.Fatalf("access %+v %v", a, err)
		}
	})
	t.Run("RemoveDevice", func(t *testing.T) {
		u := premiumUser(t, env)
		testutil.Must(t, env.Store.ClaimDevice(bg, u, "old"))
		eachFailure(t, env, func(st *store.Store) error {
			return st.RemoveDevice(bg, u, store.DeviceHandle(u, "old"), "new", now)
		})
		// The update frees nothing (as if the slot had been given up meanwhile).
		testutil.Must(t, env.Store.ClaimDevice(bg, u, "racy"))
		env.Exec(`CREATE OR REPLACE FUNCTION test_skip_row() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RETURN NULL; END $$`)
		env.Exec(`CREATE TRIGGER test_skip BEFORE UPDATE ON user_devices FOR EACH ROW EXECUTE FUNCTION test_skip_row()`)
		err := env.Store.RemoveDevice(bg, u, store.DeviceHandle(u, "racy"), "", now)
		env.Exec(`DROP TRIGGER test_skip ON user_devices`)
		if !errors.Is(err, store.ErrNotFound) {
			t.Fatalf("no row updated: %v", err)
		}
	})
}

func TestDictationAndDictionaryStatementFailures(t *testing.T) {
	env := faultEnv(t)
	now := time.Now()
	t.Run("RecordDictation", func(t *testing.T) {
		u := newUser(t, env, false)
		eachFailure(t, env, func(st *store.Store) error {
			_, _, err := st.RecordDictation(bg, u, now, 420, time.Time{}, "k1", 3, 4, 10)
			return err
		})
		eachFailure(t, env, func(st *store.Store) error {
			_, _, err := st.DictationToday(bg, u, now, 420)
			return err
		})
	})
	t.Run("ImportPronunciation", func(t *testing.T) {
		testutil.Must(t, env.Store.SaveDictEntry(bg, store.DictEntry{Lemma: "zebra", Lang: "vi", Meaning: "ngựa vằn", Source: "llm", Quality: 10},
			[]string{"zebras", "", "zebra"}))
		eachFailure(t, env, func(st *store.Store) error {
			n, missing, err := st.ImportPronunciation(bg, "vi", []store.PronUpdate{{Lemma: "zebra", Tip: "tip"}, {Lemma: "nope", Tip: "x"}})
			if err == nil && (n != 1 || len(missing) != 1) {
				t.Errorf("updated %d missing %v", n, missing)
			}
			return err
		})
		if n, missing, err := env.Store.ImportPronunciation(bg, "vi", nil); n != 0 || missing != nil || err != nil {
			t.Fatalf("empty import: %d %v %v", n, missing, err)
		}
	})
	t.Run("SaveDictEntry", func(t *testing.T) {
		eachFailure(t, env, func(st *store.Store) error {
			return st.SaveDictEntry(bg, store.DictEntry{Lemma: "lion", Lang: "vi", Meaning: "sư tử", Source: "llm", Quality: 10}, []string{"", "lions"})
		})
		eachFailure(t, env, func(st *store.Store) error {
			entries, forms, err := st.DictionaryDump(bg, "vi")
			if err == nil && (entries["lion"].Meaning != "sư tử" || forms["lions"] != "lion") {
				t.Errorf("dump %v %v", entries, forms)
			}
			return err
		})
	})
}
