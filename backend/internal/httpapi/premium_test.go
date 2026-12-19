package httpapi

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"log/slog"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"
	"google.golang.org/api/androidpublisher/v3"

	"github.com/solotubeapp/solo-tube/backend/internal/config"
	"github.com/solotubeapp/solo-tube/backend/internal/iap"
	"github.com/solotubeapp/solo-tube/backend/internal/iap/iaptest"
	"github.com/solotubeapp/solo-tube/backend/internal/pipeline"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

const (
	testBundle  = "com.solotube.soloTube"
	testPackage = "com.solotube.solo_tube"
	rtdnToken   = "rtdn-secret-0123456789abcdef0123456789"
	product12   = "solotube.premium.12m"
	product6    = "solotube.premium.6m"
)

// fakePlay is the Play Developer API.
type fakePlay struct {
	mu    sync.Mutex
	subs  map[string]*androidpublisher.SubscriptionPurchaseV2
	acked []string
	fail  bool
	// hook runs on each Subscription call, outside the lock (tests block or fail it).
	hook func(token string) error
}

func (f *fakePlay) Subscription(_ context.Context, token string) (*androidpublisher.SubscriptionPurchaseV2, error) {
	f.mu.Lock()
	hook := f.hook
	f.mu.Unlock()
	if hook != nil {
		if err := hook(token); err != nil {
			return nil, err
		}
	}
	f.mu.Lock()
	defer f.mu.Unlock()
	if f.fail {
		return nil, fmt.Errorf("play down")
	}
	sp, ok := f.subs[token]
	if !ok {
		return nil, iap.ErrNotFound
	}
	cp := *sp
	return &cp, nil
}

func (f *fakePlay) Acknowledge(_ context.Context, productID, token string) error {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.acked = append(f.acked, productID+"/"+token)
	if sp, ok := f.subs[token]; ok {
		sp.AcknowledgementState = "ACKNOWLEDGEMENT_STATE_ACKNOWLEDGED"
	}
	return nil
}

func (f *fakePlay) set(token string, sp *androidpublisher.SubscriptionPurchaseV2) {
	f.mu.Lock()
	defer f.mu.Unlock()
	f.subs[token] = sp
}

func playSub(state, product string, expiry time.Time, account string) *androidpublisher.SubscriptionPurchaseV2 {
	return &androidpublisher.SubscriptionPurchaseV2{
		SubscriptionState: state, AcknowledgementState: "ACKNOWLEDGEMENT_STATE_PENDING",
		ExternalAccountIdentifiers: &androidpublisher.ExternalAccountIdentifiers{ObfuscatedExternalAccountId: account},
		LineItems: []*androidpublisher.SubscriptionPurchaseLineItem{{ProductId: product, ExpiryTime: expiry.UTC().Format(time.RFC3339),
			AutoRenewingPlan: &androidpublisher.AutoRenewingPlan{AutoRenewEnabled: state == "SUBSCRIPTION_STATE_ACTIVE"}}},
	}
}

type iapEnv struct {
	*env
	chain *iaptest.AppleChain
	play  *fakePlay
}

func setupIAP(t *testing.T) *iapEnv {
	e := setup(t)
	chain := iaptest.NewAppleChain(true)
	play := &fakePlay{subs: map[string]*androidpublisher.SubscriptionPurchaseV2{}}
	e.api.Cfg.IAPProductIDs = []string{product6, product12}
	e.api.Cfg.GooglePlayPackage = testPackage
	e.api.Cfg.GoogleRTDNToken = rtdnToken
	e.api.IAP = IAP{Apple: &iap.AppleVerifier{Roots: chain.Roots, BundleID: testBundle, AllowSandbox: true}, Play: play}
	return &iapEnv{env: e, chain: chain, play: play}
}

type entOut struct {
	Premium        bool       `json:"premium"`
	AccountPremium bool       `json:"account_premium"`
	PremiumUntil   *time.Time `json:"premium_until"`
	Device         string     `json:"device"`
	Subscription   *struct {
		Platform  string     `json:"platform"`
		ProductID string     `json:"product_id"`
		Status    string     `json:"status"`
		ExpiresAt *time.Time `json:"expires_at"`
		AutoRenew bool       `json:"auto_renew"`
		IsTrial   bool       `json:"is_trial"`
	} `json:"subscription"`
	TranslationsPerDay int `json:"translations_per_day"`
	BonusTranslations  int `json:"bonus_translations"`
}

func (e *env) entitlement(token, device string) entOut {
	e.t.Helper()
	var out entOut
	if code := e.doFrom(device, "GET", "/v1/me/entitlement", token, nil, &out); code != 200 {
		e.t.Fatalf("entitlement: %d", code)
	}
	return out
}

func (e *env) grantPremium(token string, d time.Duration) uuid.UUID {
	e.t.Helper()
	id := e.userID(token)
	_, err := e.st.Pool.Exec(context.Background(), `UPDATE users SET premium_until = now() + $2::interval WHERE id = $1`, id, fmt.Sprintf("%d seconds", int(d.Seconds())))
	must(e.t, err)
	return id
}

func (e *iapEnv) applePurchase(token, device, jws string, out any) int {
	e.t.Helper()
	return e.doFrom(device, "POST", "/v1/iap/apple", token, map[string]string{"signed_transaction": jws}, out)
}

func (e *iapEnv) appleNotify(n map[string]any) int {
	e.t.Helper()
	return e.do("POST", "/webhooks/apple", "", map[string]string{"signedPayload": e.chain.Sign(n)}, nil)
}

func appleNote(uuid, typ string, txn, renewal string) map[string]any {
	data := map[string]any{"bundleId": testBundle, "environment": "Production", "signedTransactionInfo": txn}
	if renewal != "" {
		data["signedRenewalInfo"] = renewal
	}
	return map[string]any{"notificationType": typ, "notificationUUID": uuid, "signedDate": time.Now().UnixMilli(), "data": data}
}

// ---------------------------------------------------------------- entitlement + devices

func TestEntitlementAndDeviceLimit(t *testing.T) {
	e := setup(t)
	const tok = "dev:dina"
	// Free account: unlimited devices, Free everywhere.
	for i := range 5 {
		if ent := e.entitlement(tok, fmt.Sprintf("free-%d", i)); ent.Premium || ent.Device != store.DeviceFree || ent.TranslationsPerDay != 20 {
			t.Fatalf("free device %d: %+v", i, ent)
		}
	}
	uid := e.grantPremium(tok, 30*24*time.Hour)
	h := func(device string) string { return store.DeviceHandle(uid, device) }
	// The first three devices seen while Premium take the slots.
	for _, d := range []string{"phone", "tablet", "web"} {
		if ent := e.entitlement(tok, d); !ent.Premium || ent.Device != store.DeviceOK {
			t.Fatalf("%s: %+v", d, ent)
		}
	}
	// The fourth is told the limit; the slots hold.
	if ent := e.entitlement(tok, "laptop"); ent.Premium || !ent.AccountPremium || ent.Device != store.DeviceLimit {
		t.Fatalf("4th device: %+v", ent)
	}
	// Requests without a device id never get Premium.
	if ent := e.entitlement(tok, ""); ent.Premium || ent.Device != store.DeviceNone {
		t.Fatalf("no device: %+v", ent)
	}
	// /v1/me carries the same entitlement.
	var me struct {
		ID          string `json:"id"`
		Entitlement entOut `json:"entitlement"`
	}
	if code := e.doFrom("phone", "GET", "/v1/me", tok, nil, &me); code != 200 || !me.Entitlement.Premium || me.ID == "" {
		t.Fatalf("/me: %d %+v", code, me)
	}

	var devs struct {
		Devices []struct {
			ID         string `json:"id"`
			ThisDevice bool   `json:"this_device"`
		} `json:"devices"`
		Max          int    `json:"max"`
		RemovalsLeft int    `json:"removals_left"`
		Device       string `json:"device"`
	}
	if code := e.doFrom("laptop", "GET", "/v1/me/devices", tok, nil, &devs); code != 200 || len(devs.Devices) != 3 || devs.Max != 3 ||
		devs.RemovalsLeft != 3 || devs.Device != store.DeviceLimit {
		t.Fatalf("devices: %d %+v", code, devs)
	}
	// A device cannot remove itself; unknown devices are 404.
	if code := e.doFrom("phone", "DELETE", "/v1/me/devices/"+h("phone"), tok, nil, nil); code != 400 {
		t.Fatalf("self removal: %d", code)
	}
	if code := e.doFrom("laptop", "DELETE", "/v1/me/devices/"+h("nope"), tok, nil, nil); code != 404 {
		t.Fatalf("unknown device: %d", code)
	}
	// The DeviceLimit screen: sign out "web", Premium moves to this laptop at once.
	if code := e.doFrom("laptop", "DELETE", "/v1/me/devices/"+h("web")+"?claim=1", tok, nil, &devs); code != 200 || devs.RemovalsLeft != 2 || devs.Device != store.DeviceOK {
		t.Fatalf("remove+claim: %d %+v", code, devs)
	}
	if ent := e.entitlement(tok, "laptop"); !ent.Premium {
		t.Fatalf("laptop after claim: %+v", ent)
	}
	// The removed device is Free from its next request, with a clear state, and does
	// not come straight back even when a slot frees up.
	if ent := e.entitlement(tok, "web"); ent.Premium || ent.Device != store.DeviceRemoved {
		t.Fatalf("removed device: %+v", ent)
	}
	var w struct {
		Limit   int  `json:"limit"`
		Premium bool `json:"premium"`
	}
	e.doFrom("web", "GET", "/v1/dictation/today?tz_offset=420", tok, nil, &w)
	if w.Premium || w.Limit != 5 {
		t.Fatalf("removed device still Premium for dictation: %+v", w)
	}
	if code := e.doFrom("tablet", "DELETE", "/v1/me/devices/"+h("phone"), tok, nil, nil); code != 200 {
		t.Fatalf("remove phone: %d", code)
	}
	if ent := e.entitlement(tok, "web"); ent.Device != store.DeviceRemoved {
		t.Fatalf("removed device came back by itself: %+v", ent)
	}
	// ... until it asks to ("Use Premium on this device").
	if code := e.doFrom("web", "POST", "/v1/me/devices/claim", tok, nil, nil); code != 200 {
		t.Fatalf("claim: %d", code)
	}
	if ent := e.entitlement(tok, "web"); !ent.Premium {
		t.Fatalf("web after claim: %+v", ent)
	}
	// Full again: a claim answers 409 with the devices to pick from.
	var lim struct {
		Error   struct{ Code string } `json:"error"`
		Devices struct {
			Devices []any `json:"devices"`
		} `json:"devices"`
	}
	if code := e.doFrom("phone", "POST", "/v1/me/devices/claim", tok, nil, &lim); code != 409 || lim.Error.Code != "device_limit" || len(lim.Devices.Devices) != 3 {
		t.Fatalf("claim on full: %d %+v", code, lim)
	}
	// Third removal in 30 days is fine, the fourth is refused.
	if code := e.doFrom("tablet", "DELETE", "/v1/me/devices/"+h("web"), tok, nil, nil); code != 200 {
		t.Fatalf("3rd removal: %d", code)
	}
	e.doFrom("phone", "POST", "/v1/me/devices/claim", tok, nil, nil)
	var errOut struct {
		Error struct{ Code string } `json:"error"`
	}
	if code := e.doFrom("tablet", "DELETE", "/v1/me/devices/"+h("phone"), tok, nil, &errOut); code != 409 || errOut.Error.Code != "removal_limit" {
		t.Fatalf("4th removal: %d %+v", code, errOut)
	}
	// A Free account has no Premium to claim.
	if code := e.doFrom("x", "POST", "/v1/me/devices/claim", "dev:freebie", nil, nil); code != 403 {
		t.Fatalf("free claim: %d", code)
	}
}

func TestInactiveDevicesExpire(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	const tok = "dev:ivy"
	id := e.grantPremium(tok, 30*24*time.Hour)
	for _, d := range []string{"a", "b", "c"} {
		e.entitlement(tok, d)
	}
	_, err := e.st.Pool.Exec(ctx, `UPDATE user_devices SET last_seen_at = now() - interval '61 days' WHERE user_id = $1 AND device_id = 'a'`, id)
	must(t, err)
	_, err = e.st.Pool.Exec(ctx, `INSERT INTO iap_notifications (platform, id, received_at) VALUES ('apple', 'old', now() - interval '100 days'), ('apple', 'new', now())`)
	must(t, err)
	// The hourly maintenance frees the slot and prunes old store notifications.
	p := &pipeline.Pipeline{Store: e.st, Log: slog.New(slog.NewTextHandler(tlog{t}, nil))}
	must(t, p.RunMaintenance(ctx, time.Minute))
	var slots, notes int
	must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FROM user_devices WHERE user_id = $1 AND premium_at IS NOT NULL`, id).Scan(&slots))
	must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FROM iap_notifications`).Scan(&notes))
	if slots != 2 || notes != 1 {
		t.Fatalf("after maintenance: %d slots, %d notifications", slots, notes)
	}
	// A new device takes the freed slot; removals are not spent by the sweep.
	if ent := e.entitlement(tok, "d"); !ent.Premium {
		t.Fatalf("new device after sweep: %+v", ent)
	}
	left, err := e.st.DeviceRemovalsLeft(ctx, id, time.Now())
	if err != nil || left != 3 {
		t.Fatalf("removals left %d %v", left, err)
	}
	// The expired device is like a new one: it takes a slot by itself when one is free.
	e.api.deviceSeen = userCache{}
	_, err = e.st.Pool.Exec(ctx, `UPDATE user_devices SET premium_at = NULL WHERE user_id = $1 AND device_id = 'b'`, id)
	must(t, err)
	if ent := e.entitlement(tok, "a"); !ent.Premium {
		t.Fatalf("returning inactive device: %+v", ent)
	}
}

// ---------------------------------------------------------------- translations

func TestTranslationQuota(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	const tok = "dev:tran"
	words := []string{"zebra"}
	_, err := e.st.Pool.Exec(ctx, `INSERT INTO word_forms (form, lemma) VALUES ('zebra', 'zebra') ON CONFLICT DO NOTHING`)
	_ = err
	// Fill the dictionary so lookups need no generation.
	for i := range 25 {
		w := fmt.Sprintf("word%c%c", 'a'+i/5, 'a'+i%5)
		words = append(words, w)
		_, err := e.st.Pool.Exec(ctx, `INSERT INTO dictionary_entries (lemma, lang, pos, ipa_us, ipa_uk, meaning, definition, tip, source, quality)
			VALUES ($1, 'vi', 'noun', '', '', 'nghĩa', '', '', 'test', 1) ON CONFLICT DO NOTHING`, w)
		must(t, err)
		_, err = e.st.Pool.Exec(ctx, `INSERT INTO word_forms (form, lemma) VALUES ($1, $1) ON CONFLICT DO NOTHING`, w)
		must(t, err)
	}
	look := func(token, w, extra string) (int, http.Header) {
		t.Helper()
		req, _ := http.NewRequest("GET", e.srv.URL+"/v1/dictionary/"+w+"?lang=vi&tz_offset=420"+extra, nil)
		req.Header.Set("Authorization", "Bearer "+token)
		req.Header.Set("X-Device-Id", testDevice)
		resp, err := http.DefaultClient.Do(req)
		must(t, err)
		resp.Body.Close()
		return resp.StatusCode, resp.Header
	}
	for i := 1; i <= 20; i++ {
		code, h := look(tok, words[i], "")
		if code != 200 || h.Get("X-Translations-Used") != fmt.Sprint(i) || h.Get("X-Translations-Limit") != "20" {
			t.Fatalf("lookup %d: %d %v", i, code, h)
		}
	}
	// The same word again today is free.
	if code, h := look(tok, words[3], ""); code != 200 || h.Get("X-Translations-Used") != "20" {
		t.Fatalf("repeat: %d %v", code, h)
	}
	// Pronunciation lookups do not count (they get no translation).
	if code, _ := look(tok, words[21], "&src=audio"); code != 200 {
		t.Fatalf("audio lookup: %d", code)
	}
	if code, _ := look(tok, "bad", "&src=nope"); code != 400 {
		t.Fatalf("bad src: %d", code)
	}
	// The 21st word: limit, with the quota in the body.
	var lim struct {
		Error struct{ Code string } `json:"error"`
		Quota translationQuota      `json:"quota"`
	}
	req, _ := http.NewRequest("GET", e.srv.URL+"/v1/dictionary/"+words[21]+"?lang=vi&tz_offset=420", nil)
	req.Header.Set("Authorization", "Bearer "+tok)
	resp, err := http.DefaultClient.Do(req)
	must(t, err)
	must(t, json.NewDecoder(resp.Body).Decode(&lim))
	resp.Body.Close()
	if resp.StatusCode != 429 || lim.Error.Code != "translate_limit" || lim.Quota.Used != 20 || lim.Quota.Limit != 20 {
		t.Fatalf("limit: %d %+v", resp.StatusCode, lim)
	}
	var q translationQuota
	if code := e.do("GET", "/v1/translations/quota?tz_offset=420", tok, nil, &q); code != 200 || q.Used != 20 || q.Bonus != 0 || q.Premium {
		t.Fatalf("quota: %d %+v", code, q)
	}
	// Referral bonus (users.bonus_translations): spent one per new word.
	uid := e.userID(tok)
	must(t, e.st.AddBonusTranslations(ctx, uid, 2))
	if code, h := look(tok, words[21], ""); code != 200 || h.Get("X-Translations-Bonus") != "1" {
		t.Fatalf("bonus 1: %d %v", code, h)
	}
	if code, h := look(tok, words[21], ""); code != 200 || h.Get("X-Translations-Bonus") != "1" {
		t.Fatalf("bonus word again must be free: %d %v", code, h)
	}
	if code, _ := look(tok, words[22], ""); code != 200 {
		t.Fatalf("bonus 2: %d", code)
	}
	if code, _ := look(tok, words[23], ""); code != 429 {
		t.Fatalf("bonus used up: %d", code)
	}
	if n, _ := e.st.BonusTranslations(ctx, uid); n != 0 {
		t.Fatalf("bonus left %d", n)
	}
	// Changing the phone's time zone does not open a new day (the offset is pinned).
	req, _ = http.NewRequest("GET", e.srv.URL+"/v1/dictionary/"+words[24]+"?lang=vi&tz_offset=-600", nil)
	req.Header.Set("Authorization", "Bearer "+tok)
	resp, err = http.DefaultClient.Do(req)
	must(t, err)
	resp.Body.Close()
	if resp.StatusCode != 429 {
		t.Fatalf("tz hop opened a new day: %d", resp.StatusCode)
	}
	// Premium: unlimited, no counters.
	e.grantPremium(tok, time.Hour)
	if code, h := look(tok, words[24], ""); code != 200 || h.Get("X-Translations-Used") != "" {
		t.Fatalf("premium: %d %v", code, h)
	}
	if code := e.do("GET", "/v1/translations/quota", tok, nil, &q); code != 200 || !q.Premium {
		t.Fatalf("premium quota: %+v", q)
	}
}

// ---------------------------------------------------------------- stats

func TestDetailedStatsPremiumOnly(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	const tok = "dev:stat"
	if code := e.do("GET", "/v1/me/stats?days=30&tz_offset=420", tok, nil, nil); code != 403 {
		t.Fatalf("free stats: %d", code)
	}
	id := e.grantPremium(tok, time.Hour)
	_, err := e.st.Pool.Exec(ctx, `INSERT INTO user_words (user_id, lemma, card_state, stability, due, saved_at) VALUES
		($1, 'a', 2, 30, now() + interval '20 days', now()), ($1, 'b', 1, 1, now(), now()), ($1, 'c', 2, 40, now() + interval '30 days', now() - interval '60 days')`, id)
	must(t, err)
	_, err = e.st.Pool.Exec(ctx, `INSERT INTO word_reviews (id, user_id, lemma, rating, reviewed_at, card_state, stability, difficulty, due) VALUES
		(gen_random_uuid(), $1, 'a', 3, now(), 2, 1, 5, now()), (gen_random_uuid(), $1, 'a', 1, now(), 2, 1, 5, now()),
		(gen_random_uuid(), $1, 'b', 4, now() - interval '40 days', 2, 1, 5, now())`, id)
	must(t, err)
	must(t, e.st.AddWatchTime(ctx, id, store.LocalDate(time.Now(), 420), 600))
	var st store.LearningStats
	if code := e.do("GET", "/v1/me/stats?days=30&tz_offset=420", tok, nil, &st); code != 200 {
		t.Fatalf("stats: %d", code)
	}
	last := st.Days[len(st.Days)-1]
	if len(st.Days) != 30 || st.WordsSaved != 3 || st.WordsLearned != 2 || st.Reviews != 2 || st.Correct != 1 ||
		last.WatchSec != 600 || last.Reviews != 2 || last.Saved != 2 || st.WatchSec != 600 {
		t.Fatalf("stats %+v last=%+v", st, last)
	}
	if code := e.do("GET", "/v1/me/stats?days=400", tok, nil, nil); code != 400 {
		t.Fatalf("days bound: %d", code)
	}
}

// ---------------------------------------------------------------- App Store

func TestApplePurchaseFlow(t *testing.T) {
	e := setupIAP(t)
	const alice, bob = "dev:alice", "dev:bob"
	now := time.Now()
	aliceID := e.userID(alice)
	tx := iaptest.Transaction(testBundle, "2000", "2001", product12, now, now.AddDate(0, 0, 7))
	tx["offerType"], tx["offerDiscountType"], tx["appAccountToken"] = 1, "FREE_TRIAL", aliceID.String()
	var ent entOut
	if code := e.applePurchase(alice, "a-phone", e.chain.Sign(tx), &ent); code != 200 {
		t.Fatalf("purchase: %d", code)
	}
	if !ent.Premium || ent.Subscription == nil || !ent.Subscription.IsTrial || ent.Subscription.ProductID != product12 ||
		ent.Subscription.Platform != "apple" || !ent.Subscription.AutoRenew || ent.PremiumUntil == nil || ent.PremiumUntil.Before(now.AddDate(0, 0, 6)) {
		t.Fatalf("after purchase: %+v %+v", ent, ent.Subscription)
	}
	// Replaying the same transaction is harmless.
	if code := e.applePurchase(alice, "a-phone", e.chain.Sign(tx), &ent); code != 200 || !ent.Premium {
		t.Fatalf("replay: %d", code)
	}
	// Another signed-in account cannot take it (restore on a friend's account).
	var errOut struct {
		Error struct{ Code string } `json:"error"`
	}
	if code := e.applePurchase(bob, "b-phone", e.chain.Sign(tx), &errOut); code != 409 || errOut.Error.Code != "purchase_owned" {
		t.Fatalf("bob: %d %+v", code, errOut)
	}
	if b := e.entitlement(bob, "b-phone"); b.AccountPremium {
		t.Fatal("bob got Premium")
	}
	// Invalid input.
	for name, jws := range map[string]string{
		"garbage":     "x.y.z",
		"other chain": iaptest.NewAppleChain(true).Sign(tx),
	} {
		if code := e.applePurchase(alice, "a-phone", jws, &errOut); code != 400 || errOut.Error.Code != "invalid_purchase" {
			t.Fatalf("%s: %d %+v", name, code, errOut)
		}
	}

	// Server notifications: the trial converts (DID_RENEW) -> a year of Premium.
	renewal := e.chain.Sign(map[string]any{"originalTransactionId": "2000", "autoRenewStatus": 1, "productId": product12})
	renewed := iaptest.Transaction(testBundle, "2000", "2002", product12, now.AddDate(0, 0, 7), now.AddDate(1, 0, 7))
	if code := e.appleNotify(appleNote("n-1", "DID_RENEW", e.chain.Sign(renewed), renewal)); code != 200 {
		t.Fatalf("renew notification: %d", code)
	}
	ent = e.entitlement(alice, "a-phone")
	if ent.Subscription.IsTrial || ent.PremiumUntil.Before(now.AddDate(1, 0, 0)) {
		t.Fatalf("after renewal: %+v %+v", ent, ent.Subscription)
	}
	// A late, older notification (the trial start) does not cut the year short.
	if code := e.appleNotify(appleNote("n-0", "SUBSCRIBED", e.chain.Sign(tx), "")); code != 200 {
		t.Fatalf("late notification: %d", code)
	}
	if ent = e.entitlement(alice, "a-phone"); ent.PremiumUntil.Before(now.AddDate(1, 0, 0)) {
		t.Fatalf("stale notification applied: %+v", ent)
	}
	// Auto-renew turned off in the store: still Premium until the end, auto_renew false.
	off := e.chain.Sign(map[string]any{"originalTransactionId": "2000", "autoRenewStatus": 0, "productId": product12})
	if code := e.appleNotify(appleNote("n-2", "DID_CHANGE_RENEWAL_STATUS", e.chain.Sign(renewed), off)); code != 200 {
		t.Fatal(code)
	}
	if ent = e.entitlement(alice, "a-phone"); !ent.Premium || ent.Subscription.AutoRenew {
		t.Fatalf("renewal off: %+v %+v", ent, ent.Subscription)
	}
	// The same notification delivered twice is handled once.
	if code := e.appleNotify(appleNote("n-2", "DID_CHANGE_RENEWAL_STATUS", e.chain.Sign(renewed), renewal)); code != 200 {
		t.Fatal(code)
	}
	if ent = e.entitlement(alice, "a-phone"); ent.Subscription.AutoRenew {
		t.Fatal("duplicate notification processed again")
	}
	// Refund: Premium ends now.
	refunded := iaptest.Transaction(testBundle, "2000", "2002", product12, now.AddDate(0, 0, 7), now.AddDate(1, 0, 7))
	refunded["revocationDate"], refunded["revocationReason"] = time.Now().UnixMilli(), 0
	if code := e.appleNotify(appleNote("n-3", "REFUND", e.chain.Sign(refunded), off)); code != 200 {
		t.Fatal(code)
	}
	if ent = e.entitlement(alice, "a-phone"); ent.Premium || ent.AccountPremium || ent.PremiumUntil != nil {
		t.Fatalf("after refund: %+v", ent)
	}
	// Unverifiable notifications are refused (Apple will retry; nothing changes).
	if code := e.do("POST", "/webhooks/apple", "", map[string]string{"signedPayload": "a.b.c"}, nil); code != 400 {
		t.Fatalf("bad notification: %d", code)
	}
	if code := e.appleNotify(map[string]any{"notificationType": "TEST", "notificationUUID": "t-1", "data": map[string]any{"bundleId": testBundle}}); code != 200 {
		t.Fatalf("test notification: %d", code)
	}
}

func TestAppleNotificationBeforeApp(t *testing.T) {
	e := setupIAP(t)
	const carol = "dev:carol"
	carolID := e.userID(carol)
	now := time.Now()
	start := now.AddDate(0, -6, 0)
	tx := iaptest.Transaction(testBundle, "5000", "5001", product6, start, now.Add(time.Hour))
	tx["appAccountToken"] = carolID.String()
	// The store's notification arrives first: appAccountToken links it to Carol.
	if code := e.appleNotify(appleNote("c-1", "SUBSCRIBED", e.chain.Sign(tx), "")); code != 200 {
		t.Fatal(code)
	}
	if ent := e.entitlement(carol, "c-phone"); !ent.Premium || ent.Subscription.ProductID != product6 {
		t.Fatalf("carol: %+v", ent)
	}
	// The period ended and the renewal payment failed: the grace period keeps Premium.
	tx["expiresDate"] = now.Add(-time.Hour).UnixMilli()
	grace := e.chain.Sign(map[string]any{"originalTransactionId": "5000", "autoRenewStatus": 1, "isInBillingRetryPeriod": true,
		"gracePeriodExpiresDate": now.AddDate(0, 0, 6).UnixMilli()})
	if code := e.appleNotify(appleNote("c-2", "DID_FAIL_TO_RENEW", e.chain.Sign(tx), grace)); code != 200 {
		t.Fatal(code)
	}
	ent := e.entitlement(carol, "c-phone")
	if !ent.Premium || ent.Subscription.Status != store.SubGrace || ent.PremiumUntil.Before(now.AddDate(0, 0, 5)) {
		t.Fatalf("grace: %+v %+v", ent, ent.Subscription)
	}
	// Grace over, still failing: billing retry, no Premium.
	retry := e.chain.Sign(map[string]any{"originalTransactionId": "5000", "autoRenewStatus": 1, "isInBillingRetryPeriod": true})
	if code := e.appleNotify(appleNote("c-3", "GRACE_PERIOD_EXPIRED", e.chain.Sign(tx), retry)); code != 200 {
		t.Fatal(code)
	}
	if ent := e.entitlement(carol, "c-phone"); ent.AccountPremium || ent.Subscription != nil && ent.Subscription.Status != store.SubBillingRetry {
		t.Fatalf("billing retry: %+v", ent)
	}
}

func TestGuestPurchaseMovesOnSignIn(t *testing.T) {
	e := setupIAP(t)
	const guest, acct = "dev:anon-gina", "dev:gina"
	now := time.Now()
	tx := e.chain.Sign(iaptest.Transaction(testBundle, "7000", "7001", product12, now, now.AddDate(1, 0, 0)))
	if code := e.applePurchase(guest, "g-phone", tx, nil); code != 200 {
		t.Fatalf("guest purchase: %d", code)
	}
	// Signing in merges the guest: the subscription comes along.
	acctID := e.userID(acct)
	guestID := e.userID(guest)
	must(t, e.st.MergeUsers(context.Background(), guestID, acctID))
	if ent := e.entitlement(acct, "g-phone"); !ent.Premium {
		t.Fatalf("after merge: %+v", ent)
	}
	// Restoring on a new install (a new guest) takes the purchase back from... no: the
	// owner is now a signed-in account, so another guest cannot take it.
	if code := e.applePurchase("dev:anon-other", "o-phone", tx, nil); code != 409 {
		t.Fatalf("restore by another guest: %d", code)
	}
	// A guest's purchase restored by a signed-in account moves to it.
	tx2 := e.chain.Sign(iaptest.Transaction(testBundle, "8000", "8001", product6, now, now.AddDate(0, 6, 0)))
	e.applePurchase("dev:anon-hal", "h-phone", tx2, nil)
	if code := e.applePurchase("dev:hal", "h-phone", tx2, nil); code != 200 {
		t.Fatalf("restore from guest: %d", code)
	}
	if ent := e.entitlement("dev:anon-hal", "h-phone"); ent.AccountPremium {
		t.Fatalf("guest kept Premium after the move: %+v", ent)
	}
}

func TestIAPUnavailable(t *testing.T) {
	e := setup(t)
	var out struct {
		Error struct{ Code string } `json:"error"`
	}
	for _, p := range []string{"/v1/iap/apple", "/v1/iap/google"} {
		if code := e.do("POST", p, "dev:u", map[string]string{}, &out); code != 503 || out.Error.Code != "iap_unavailable" {
			t.Fatalf("%s: %d %+v", p, code, out)
		}
	}
	for _, p := range []string{"/webhooks/apple", "/webhooks/google"} {
		if code := e.do("POST", p, "", map[string]string{}, &out); code != 503 {
			t.Fatalf("%s: %d", p, code)
		}
	}
}

// ---------------------------------------------------------------- Google Play

func rtdnBody(msgID string, kind int, token string, voided bool) map[string]any {
	n := map[string]any{"version": "1.0", "packageName": testPackage, "eventTimeMillis": "1"}
	if voided {
		n["voidedPurchaseNotification"] = map[string]any{"purchaseToken": token, "orderId": "GPA.1", "productType": 1, "refundType": 1}
	} else {
		n["subscriptionNotification"] = map[string]any{"version": "1.0", "notificationType": kind, "purchaseToken": token, "subscriptionId": product12}
	}
	raw, _ := json.Marshal(n)
	return map[string]any{"message": map[string]any{"data": base64.StdEncoding.EncodeToString(raw), "messageId": msgID}, "subscription": "projects/p/subscriptions/s"}
}

func TestGooglePurchaseFlow(t *testing.T) {
	e := setupIAP(t)
	const dan = "dev:dan"
	danID := e.userID(dan)
	now := time.Now()
	e.play.set("tok-1", playSub("SUBSCRIPTION_STATE_ACTIVE", product12, now.AddDate(0, 0, 7), danID.String()))
	var ent entOut
	if code := e.do("POST", "/v1/iap/google", dan, map[string]string{"product_id": product12, "purchase_token": "tok-1"}, &ent); code != 200 || !ent.Premium ||
		ent.Subscription.Platform != "google" {
		t.Fatalf("purchase: %d %+v", code, ent)
	}
	if len(e.play.acked) != 1 || e.play.acked[0] != product12+"/tok-1" {
		t.Fatalf("acknowledged: %v", e.play.acked)
	}
	// Unknown tokens are rejected, products this server does not sell are not accepted
	// (a configuration problem: 422); the store being down is retryable.
	var errOut struct {
		Error struct{ Code string } `json:"error"`
	}
	if code := e.do("POST", "/v1/iap/google", dan, map[string]string{"product_id": product12, "purchase_token": "nope"}, &errOut); code != 400 {
		t.Fatalf("unknown token: %d", code)
	}
	if code := e.do("POST", "/v1/iap/google", dan, map[string]string{"product_id": "x", "purchase_token": "tok-1"}, nil); code != 422 {
		t.Fatalf("unknown product: %d", code)
	}
	e.play.fail = true
	if code := e.do("POST", "/v1/iap/google", dan, map[string]string{"product_id": product12, "purchase_token": "tok-1"}, &errOut); code != 502 || errOut.Error.Code != "store_unavailable" {
		t.Fatalf("play down: %d %+v", code, errOut)
	}
	e.play.fail = false
	// One purchase, one account: Erin cannot use Dan's token.
	if code := e.do("POST", "/v1/iap/google", "dev:erin", map[string]string{"product_id": product12, "purchase_token": "tok-1"}, &errOut); code != 409 {
		t.Fatalf("token reuse: %d", code)
	}

	push := func(body map[string]any, auth string) int {
		return e.do("POST", "/webhooks/google"+auth, "", body, nil)
	}
	// RTDN needs the push token.
	if code := push(rtdnBody("m-0", 2, "tok-1", false), ""); code != 401 {
		t.Fatalf("unauthenticated push: %d", code)
	}
	auth := "?token=" + rtdnToken
	// Upgrade 12m -> new token linked to the old one: Premium continues on the new token,
	// the old one is replaced.
	up := playSub("SUBSCRIPTION_STATE_ACTIVE", product6, now.AddDate(0, 6, 0), danID.String())
	up.LinkedPurchaseToken = "tok-1"
	e.play.set("tok-2", up)
	if code := push(rtdnBody("m-1", 4, "tok-2", false), auth); code != 204 {
		t.Fatalf("rtdn: %d", code)
	}
	var status string
	must(t, e.st.Pool.QueryRow(context.Background(), `SELECT status FROM subscriptions WHERE original_id = 'tok-1'`).Scan(&status))
	if status != store.SubReplaced {
		t.Fatalf("old token status %s", status)
	}
	ent = e.entitlement(dan, testDevice)
	if !ent.Premium || ent.Subscription.ProductID != product6 {
		t.Fatalf("after upgrade: %+v %+v", ent, ent.Subscription)
	}
	// Account hold: no Premium.
	e.play.set("tok-2", playSub("SUBSCRIPTION_STATE_ON_HOLD", product6, now.Add(-time.Hour), danID.String()))
	if code := push(rtdnBody("m-2", 5, "tok-2", false), auth); code != 204 {
		t.Fatal(code)
	}
	if ent = e.entitlement(dan, testDevice); ent.AccountPremium {
		t.Fatalf("on hold: %+v", ent)
	}
	// Recovered (order GPA.1 paid the current period).
	recovered := playSub("SUBSCRIPTION_STATE_ACTIVE", product6, now.AddDate(0, 6, 0), danID.String())
	recovered.LineItems[0].LatestSuccessfulOrderId = "GPA.1"
	e.play.set("tok-2", recovered)
	if code := push(rtdnBody("m-3", 1, "tok-2", false), auth); code != 204 {
		t.Fatal(code)
	}
	if ent = e.entitlement(dan, testDevice); !ent.Premium {
		t.Fatalf("recovered: %+v", ent)
	}
	// Duplicate delivery is a no-op; voiding the current order (refund) revokes.
	if code := push(rtdnBody("m-3", 1, "tok-2", false), auth); code != 204 {
		t.Fatal(code)
	}
	if code := push(rtdnBody("m-4", 0, "tok-2", true), auth); code != 204 {
		t.Fatal(code)
	}
	if ent = e.entitlement(dan, testDevice); ent.AccountPremium {
		t.Fatalf("voided: %+v", ent)
	}
	// The Play API being down: 5xx so Pub/Sub redelivers, and the redelivery is processed.
	e.play.fail = true
	if code := push(rtdnBody("m-5", 2, "tok-2", false), auth); code < 500 {
		t.Fatalf("play down: %d", code)
	}
	e.play.fail = false
	if code := push(rtdnBody("m-5", 2, "tok-2", false), auth); code != 204 {
		t.Fatalf("redelivery: %d", code)
	}
	// A purchase made before the app could send it: RTDN links it by the account id.
	fay := e.userID("dev:fay")
	e.play.set("tok-9", playSub("SUBSCRIPTION_STATE_ACTIVE", product12, now.AddDate(1, 0, 0), fay.String()))
	if code := push(rtdnBody("m-9", 4, "tok-9", false), auth); code != 204 {
		t.Fatal(code)
	}
	if ent := e.entitlement("dev:fay", "f"); !ent.Premium {
		t.Fatalf("rtdn first: %+v", ent)
	}
	// Garbage and other apps' messages are acknowledged without effect.
	if code := e.do("POST", "/webhooks/google"+auth, "", map[string]any{"message": map[string]any{"data": "!!", "messageId": "x"}}, nil); code != 204 {
		t.Fatalf("garbage: %d", code)
	}
	if code := e.do("POST", "/webhooks/google"+auth, "", map[string]any{"message": map[string]any{
		"data": base64.StdEncoding.EncodeToString([]byte(`{"packageName":"other","testNotification":{"version":"1"}}`)), "messageId": "y"}}, nil); code != 204 {
		t.Fatalf("other package: %d", code)
	}
}

func TestGooglePushOIDC(t *testing.T) {
	e := setupIAP(t)
	g := iaptest.NewGoogle()
	defer g.Close()
	const aud, email = "https://api.example/webhooks/google", "rtdn@p.iam.gserviceaccount.com"
	e.api.IAP.Push = &iap.PushVerifier{Audience: aud, Email: email, CertsURL: g.Certs.URL}
	body := rtdnBody("o-1", 4, "missing", false)
	send := func(tok string) int {
		raw, _ := json.Marshal(body)
		req, _ := http.NewRequest("POST", e.srv.URL+"/webhooks/google", strings.NewReader(string(raw)))
		req.Header.Set("Authorization", "Bearer "+tok)
		resp, err := http.DefaultClient.Do(req)
		must(t, err)
		resp.Body.Close()
		return resp.StatusCode
	}
	if code := send(g.Token(iaptest.PushClaims("https://other", email))); code != 401 {
		t.Fatalf("wrong audience: %d", code)
	}
	if code := send(g.Token(iaptest.PushClaims(aud, email))); code != 204 {
		t.Fatalf("valid push: %d", code)
	}
}

func TestSubscriptionStore(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	u := e.userID("dev:sam")
	now := time.Now()
	exp := now.Add(time.Hour)
	res, err := e.st.SaveSubscription(ctx, store.Subscription{Platform: "apple", OriginalID: "o1", ProductID: product6, Status: store.SubActive,
		ExpiresAt: &exp, StateAt: now}, &u, nil)
	if err != nil || res.PremiumUntil == nil || !res.PremiumUntil.Equal(exp.Truncate(time.Microsecond)) {
		t.Fatalf("save: %+v %v", res, err)
	}
	// Grace adds the grace period; billing retry gives nothing.
	g := now.Add(48 * time.Hour)
	res, _ = e.st.SaveSubscription(ctx, store.Subscription{Platform: "apple", OriginalID: "o1", ProductID: product6, Status: store.SubGrace,
		ExpiresAt: &exp, GraceUntil: &g, StateAt: now}, nil, nil)
	if res.PremiumUntil == nil || res.PremiumUntil.Before(now.Add(47*time.Hour)) {
		t.Fatalf("grace: %+v", res)
	}
	res, _ = e.st.SaveSubscription(ctx, store.Subscription{Platform: "apple", OriginalID: "o1", ProductID: product6, Status: store.SubBillingRetry,
		ExpiresAt: &exp, StateAt: now.Add(time.Second)}, nil, nil)
	if res.PremiumUntil != nil {
		t.Fatalf("billing retry: %+v", res)
	}
	// Recompute is idempotent and takes the best of several subscriptions.
	far := now.AddDate(1, 0, 0)
	_, err = e.st.SaveSubscription(ctx, store.Subscription{Platform: "google", OriginalID: "g1", ProductID: product12, Status: store.SubActive,
		ExpiresAt: &far, StateAt: now}, &u, nil)
	must(t, err)
	a, _ := e.st.RecomputePremium(ctx, u)
	b, _ := e.st.RecomputePremium(ctx, u)
	if a == nil || b == nil || !a.Equal(*b) || a.Before(now.AddDate(0, 11, 0)) {
		t.Fatalf("recompute: %v %v", a, b)
	}
	// Deleting the account keeps the subscription row (unlinked) for the store's events.
	must(t, e.st.DeleteUser(ctx, u))
	owner, err := e.st.SubscriptionOwner(ctx, "google", "g1")
	if err != nil || owner != nil {
		t.Fatalf("after delete: %v %v", owner, err)
	}
	// ...and a new account can restore it.
	v := e.userID("dev:sam2")
	if _, err := e.st.SaveSubscription(ctx, store.Subscription{Platform: "google", OriginalID: "g1", ProductID: product12, Status: store.SubActive,
		ExpiresAt: &far, StateAt: now}, &v, nil); err != nil {
		t.Fatalf("restore after delete: %v", err)
	}
}

// The web app runs on another origin: the browser only lets it read the translation
// counters when CORS exposes them.
func TestCORSExposesTranslationHeaders(t *testing.T) {
	s := &Server{Cfg: config.Config{CORSOrigins: []string{"https://app.example"}}}
	h := s.cors(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { w.WriteHeader(http.StatusOK) }))
	req := httptest.NewRequest(http.MethodGet, "/v1/dictionary/run?src=tap", nil)
	req.Header.Set("Origin", "https://app.example")
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)
	exposed := rec.Header().Get("Access-Control-Expose-Headers")
	for _, name := range []string{"X-Translations-Used", "X-Translations-Limit", "X-Translations-Bonus"} {
		if !strings.Contains(exposed, name) {
			t.Fatalf("%s not exposed: %q", name, exposed)
		}
	}
	if !strings.Contains(rec.Header().Get("Access-Control-Allow-Headers"), "X-Device-Name") {
		t.Fatal("X-Device-Name not allowed")
	}
}
