package httpapi

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"maps"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/solotubeapp/solo-tube/backend/internal/iap/iaptest"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// In-App Purchase hardening (review of wave 3): ordering of store states, ownership,
// notification deduplication, voided purchases, products and environments.

// with returns a copy of a payload with some fields changed.
func with(m map[string]any, kv ...any) map[string]any {
	out := maps.Clone(m)
	for i := 0; i+1 < len(kv); i += 2 {
		out[kv[i].(string)] = kv[i+1]
	}
	return out
}

// appleNoteAt is appleNote signed by Apple at a given time.
func appleNoteAt(id, typ, txn, renewal string, signed time.Time) map[string]any {
	n := appleNote(id, typ, txn, renewal)
	n["signedDate"] = signed.UnixMilli()
	return n
}

func (e *iapEnv) subStatus(original string) (status string, owner *uuid.UUID, autoRenew bool) {
	e.t.Helper()
	err := e.st.Pool.QueryRow(context.Background(), `SELECT status, user_id, auto_renew FROM subscriptions WHERE original_id = $1`, original).
		Scan(&status, &owner, &autoRenew)
	if err != nil {
		e.t.Fatalf("subscription %s: %v", original, err)
	}
	return status, owner, autoRenew
}

// Review #1: the refund is the newer state of the same transaction; the JWS the device
// kept from before the refund must not bring Premium back.
func TestAppleRefundNotUndoneByReplay(t *testing.T) {
	e := setupIAP(t)
	const alice = "dev:alice"
	now := time.Now()
	bought := now.Add(-2 * time.Hour)
	tx := iaptest.Transaction(testBundle, "9100", "9101", product12, bought, now.AddDate(1, 0, 0))
	tx["signedDate"] = bought.UnixMilli()
	jws := e.chain.Sign(tx)
	var ent entOut
	if code := e.applePurchase(alice, "a-phone", jws, &ent); code != 200 || !ent.Premium {
		t.Fatalf("purchase: %d %+v", code, ent)
	}
	refunded := with(tx, "revocationDate", now.Add(-time.Hour).UnixMilli(), "revocationReason", 0, "signedDate", now.Add(-time.Hour).UnixMilli())
	if code := e.appleNotify(appleNoteAt("r-1", "REFUND", e.chain.Sign(refunded), "", now.Add(-time.Hour))); code != 200 {
		t.Fatal(code)
	}
	if ent = e.entitlement(alice, "a-phone"); ent.AccountPremium {
		t.Fatalf("after refund: %+v", ent)
	}
	// The old JWS posted again (proxy, jailbroken device): still refunded.
	if code := e.applePurchase(alice, "a-phone", jws, &ent); code != 200 || ent.AccountPremium || ent.PremiumUntil != nil {
		t.Fatalf("replayed pre-refund JWS: %d %+v", code, ent)
	}
	// A late notification about the original purchase changes nothing either.
	if code := e.appleNotify(appleNoteAt("r-0", "SUBSCRIBED", jws, "", bought)); code != 200 {
		t.Fatal(code)
	}
	if ent = e.entitlement(alice, "a-phone"); ent.AccountPremium {
		t.Fatalf("late SUBSCRIBED undid the refund: %+v", ent)
	}
	// A device-held JWS of the same transaction without the revocation cannot undo it,
	// even when signed later: only Apple (notification / Server API) can reverse a refund.
	fresh := with(tx, "signedDate", now.UnixMilli())
	if code := e.applePurchase(alice, "a-phone", e.chain.Sign(fresh), &ent); code != 200 || ent.AccountPremium {
		t.Fatalf("client un-revoked: %d %+v", code, ent)
	}
	if status, _, _ := e.subStatus("9100"); status != store.SubRevoked {
		t.Fatalf("status %s", status)
	}
	// REFUND_REVERSED from Apple restores it.
	if code := e.appleNotify(appleNoteAt("r-2", "REFUND_REVERSED", e.chain.Sign(fresh), "", now)); code != 200 {
		t.Fatal(code)
	}
	if ent = e.entitlement(alice, "a-phone"); !ent.AccountPremium {
		t.Fatalf("refund reversed: %+v", ent)
	}
}

// Review #15: renewal-preference changes of the same transaction apply in the store's
// order (signedDate), not in arrival order.
func TestAppleRenewalChangesApplyInStoreOrder(t *testing.T) {
	e := setupIAP(t)
	const carol = "dev:carol"
	now := time.Now()
	tx := iaptest.Transaction(testBundle, "9200", "9201", product6, now.Add(-time.Hour), now.AddDate(0, 6, 0))
	if code := e.applePurchase(carol, "c", e.chain.Sign(tx), nil); code != 200 {
		t.Fatal(code)
	}
	t1, t2 := now.Add(time.Second), now.Add(2*time.Second)
	off := e.chain.Sign(map[string]any{"originalTransactionId": "9200", "autoRenewStatus": 0, "productId": product6, "signedDate": t1.UnixMilli()})
	on := e.chain.Sign(map[string]any{"originalTransactionId": "9200", "autoRenewStatus": 1, "productId": product6, "signedDate": t2.UnixMilli()})
	// Turned off, then on again; Apple delivers the "on" first.
	if code := e.appleNotify(appleNoteAt("o-2", "DID_CHANGE_RENEWAL_STATUS", e.chain.Sign(with(tx, "signedDate", t2.UnixMilli())), on, t2)); code != 200 {
		t.Fatal(code)
	}
	if code := e.appleNotify(appleNoteAt("o-1", "DID_CHANGE_RENEWAL_STATUS", e.chain.Sign(with(tx, "signedDate", t1.UnixMilli())), off, t1)); code != 200 {
		t.Fatal(code)
	}
	if ent := e.entitlement(carol, "c"); ent.Subscription == nil || !ent.Subscription.AutoRenew {
		t.Fatalf("older renewal change applied last: %+v", ent.Subscription)
	}
	// Turned off again; then the app sends its (newer-signed) copy of the transaction,
	// which knows nothing about renewal: the store's answer stands.
	t3 := now.Add(3 * time.Second)
	off3 := e.chain.Sign(map[string]any{"originalTransactionId": "9200", "autoRenewStatus": 0, "productId": product6, "signedDate": t3.UnixMilli()})
	if code := e.appleNotify(appleNoteAt("o-3", "DID_CHANGE_RENEWAL_STATUS", e.chain.Sign(with(tx, "signedDate", t3.UnixMilli())), off3, t3)); code != 200 {
		t.Fatal(code)
	}
	if code := e.applePurchase(carol, "c", e.chain.Sign(with(tx, "signedDate", now.Add(time.Minute).UnixMilli())), nil); code != 200 {
		t.Fatal(code)
	}
	if ent := e.entitlement(carol, "c"); !ent.Premium || ent.Subscription.AutoRenew {
		t.Fatalf("device payload overwrote the renewal preference: %+v", ent.Subscription)
	}
}

// Review #2: a purchase made for one signed-in account (appAccountToken) cannot be
// claimed by another signed-in account; it is linked to the account it was made for.
func TestApplePurchaseMadeForAnotherAccount(t *testing.T) {
	e := setupIAP(t)
	const alice, bob = "dev:alice", "dev:bob"
	now := time.Now()
	aliceID := e.userID(alice)
	tx := iaptest.Transaction(testBundle, "9300", "9301", product12, now, now.AddDate(1, 0, 0))
	tx["appAccountToken"] = aliceID.String()
	var eb errBody
	if code := e.applePurchase(bob, "b-phone", e.chain.Sign(tx), &eb); code != 409 || eb.Error.Code != "purchase_owned" {
		t.Fatalf("bob claimed alice's purchase: %d %+v", code, eb)
	}
	if ent := e.entitlement(bob, "b-phone"); ent.AccountPremium {
		t.Fatal("bob got Premium")
	}
	if _, owner, _ := e.subStatus("9300"); owner == nil || *owner != aliceID {
		t.Fatalf("owner %v, want alice", owner)
	}
	if ent := e.entitlement(alice, "a-phone"); !ent.Premium {
		t.Fatalf("alice: %+v", ent)
	}
	if code := e.applePurchase(alice, "a-phone", e.chain.Sign(tx), nil); code != 200 {
		t.Fatalf("alice: %d", code)
	}
	// Made for a guest (who then signed in elsewhere) or a deleted account: the
	// signed-in account that restores it takes it.
	guest := e.userID("dev:anon-gus")
	tx2 := iaptest.Transaction(testBundle, "9400", "9401", product6, now, now.AddDate(0, 6, 0))
	tx2["appAccountToken"] = guest.String()
	if code := e.applePurchase(bob, "b-phone", e.chain.Sign(tx2), nil); code != 200 {
		t.Fatalf("guest's purchase: %d", code)
	}
	tx3 := iaptest.Transaction(testBundle, "9500", "9501", product6, now, now.AddDate(0, 6, 0))
	tx3["appAccountToken"] = uuid.NewString()
	if code := e.applePurchase(bob, "b-phone", e.chain.Sign(tx3), nil); code != 200 {
		t.Fatalf("unknown account's purchase: %d", code)
	}
}

// Review #3: the app's POST and the store's first notification race on a row that does
// not exist yet; the purchase must end up linked to the claimer every time.
func TestSubscriptionFirstSaveRace(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	u := e.userID("dev:racer")
	ghost := uuid.New() // a guest merged away: the notification's hint no longer exists
	exp := time.Now().Add(time.Hour)
	for i := range 60 {
		orig := "race-" + itoa64(int64(i))
		sub := store.Subscription{Platform: "apple", OriginalID: orig, ProductID: product6, Status: store.SubActive, ExpiresAt: &exp, StateAt: time.Now()}
		var hint *uuid.UUID
		if i%2 == 1 {
			hint = &ghost
		}
		var wg sync.WaitGroup
		errs := make([]error, 2)
		wg.Add(2)
		go func() { defer wg.Done(); _, errs[0] = e.st.SaveSubscription(ctx, sub, &u, hint) }()
		go func() { defer wg.Done(); _, errs[1] = e.st.SaveSubscription(ctx, sub, nil, hint) }()
		wg.Wait()
		if errs[0] != nil || errs[1] != nil {
			t.Fatalf("round %d: %v", i, errors.Join(errs...))
		}
		owner, err := e.st.SubscriptionOwner(ctx, "apple", orig)
		if err != nil || owner == nil || *owner != u {
			t.Fatalf("round %d: owner %v %v", i, owner, err)
		}
	}
}

// Review #4: a redelivery that arrives while the first delivery is still being
// processed must not be acknowledged unless the state was stored.
func TestGoogleNotificationRedeliveryDuringProcessing(t *testing.T) {
	e := setupIAP(t)
	auth := "?token=" + rtdnToken
	ivy := e.userID("dev:ivy")
	e.play.set("tok-r", playSub("SUBSCRIPTION_STATE_ACTIVE", product12, time.Now().AddDate(1, 0, 0), ivy.String()))
	inFirst, release := make(chan struct{}), make(chan struct{})
	var once sync.Once
	e.play.hook = func(string) error {
		first := false
		once.Do(func() { first = true })
		if first {
			close(inFirst)
			<-release
			return errors.New("play down")
		}
		return nil
	}
	codes := make(chan int, 1)
	go func() { codes <- e.do("POST", "/webhooks/google"+auth, "", rtdnBody("dup-1", 4, "tok-r", false), nil) }()
	<-inFirst
	second := e.do("POST", "/webhooks/google"+auth, "", rtdnBody("dup-1", 4, "tok-r", false), nil)
	close(release)
	first := <-codes
	if first < 500 {
		t.Fatalf("first delivery (Play down): %d", first)
	}
	if second/100 == 2 {
		if ent := e.entitlement("dev:ivy", "i"); !ent.Premium {
			t.Fatalf("redelivery acknowledged (%d) but nothing stored", second)
		}
	}
}

func rtdnVoided(msgID, token, orderID string) map[string]any {
	n := map[string]any{"version": "1.0", "packageName": testPackage, "eventTimeMillis": "1",
		"voidedPurchaseNotification": map[string]any{"purchaseToken": token, "orderId": orderID, "productType": 1, "refundType": 1}}
	raw, _ := json.Marshal(n)
	return map[string]any{"message": map[string]any{"data": base64.StdEncoding.EncodeToString(raw), "messageId": msgID}}
}

// Review #5: a voided order revokes only when it is the subscription's current order
// or Play itself no longer gives access.
func TestGoogleVoidedPurchase(t *testing.T) {
	e := setupIAP(t)
	auth := "?token=" + rtdnToken
	const jo = "dev:jo"
	joID := e.userID(jo)
	now := time.Now()
	sp := playSub("SUBSCRIPTION_STATE_ACTIVE", product12, now.AddDate(1, 0, 0), joID.String())
	sp.LineItems[0].LatestSuccessfulOrderId = "GPA.1-1"
	e.play.set("tok-v", sp)
	if code := e.do("POST", "/v1/iap/google", jo, map[string]string{"product_id": product12, "purchase_token": "tok-v"}, nil); code != 200 {
		t.Fatal(code)
	}
	// The refund of an earlier order (Play still reports the subscription active).
	if code := e.do("POST", "/webhooks/google"+auth, "", rtdnVoided("v-1", "tok-v", "GPA.1-0"), nil); code != 204 {
		t.Fatal(code)
	}
	if ent := e.entitlement(jo, testDevice); !ent.Premium {
		t.Fatalf("refund of an old order cut Premium: %+v", ent)
	}
	// The current order refunded: revoked.
	if code := e.do("POST", "/webhooks/google"+auth, "", rtdnVoided("v-2", "tok-v", "GPA.1-1"), nil); code != 204 {
		t.Fatal(code)
	}
	if ent := e.entitlement(jo, testDevice); ent.AccountPremium {
		t.Fatalf("current order voided: %+v", ent)
	}
	if status, _, _ := e.subStatus("tok-v"); status != store.SubRevoked {
		t.Fatalf("status %s", status)
	}
	// Play reports the subscription expired (revoked in the console): revoked whatever the order.
	sp2 := playSub("SUBSCRIPTION_STATE_ACTIVE", product6, now.AddDate(0, 6, 0), joID.String())
	e.play.set("tok-w", sp2)
	if code := e.do("POST", "/v1/iap/google", jo, map[string]string{"product_id": product6, "purchase_token": "tok-w"}, nil); code != 200 {
		t.Fatal(code)
	}
	e.play.set("tok-w", playSub("SUBSCRIPTION_STATE_EXPIRED", product6, now.Add(-time.Minute), joID.String()))
	if code := e.do("POST", "/webhooks/google"+auth, "", rtdnVoided("v-3", "tok-w", "GPA.9-9"), nil); code != 204 {
		t.Fatal(code)
	}
	if status, _, _ := e.subStatus("tok-w"); status != store.SubRevoked {
		t.Fatalf("status %s", status)
	}
}

// Review #16: notifications for products this app does not sell are ignored, and
// sandbox purchases need APPLE_ALLOW_SANDBOX and are marked as such.
func TestAppleProductsAndSandbox(t *testing.T) {
	e := setupIAP(t)
	now := time.Now()
	kim := e.userID("dev:kim")
	other := iaptest.Transaction(testBundle, "9600", "9601", "solotube.other.sub", now, now.AddDate(1, 0, 0))
	other["appAccountToken"] = kim.String()
	if code := e.appleNotify(appleNote("p-1", "SUBSCRIBED", e.chain.Sign(other), "")); code != 200 {
		t.Fatal(code)
	}
	if ent := e.entitlement("dev:kim", "k"); ent.AccountPremium {
		t.Fatalf("unknown product granted Premium: %+v", ent)
	}
	// Sandbox purchases: refused unless allowed, and then marked.
	sb := iaptest.Transaction(testBundle, "9700", "9701", product12, now, now.Add(time.Hour))
	sb["environment"] = "Sandbox"
	e.api.IAP.Apple.AllowSandbox = false
	var eb errBody
	if code := e.applePurchase("dev:kim", "k", e.chain.Sign(sb), &eb); code != 422 || eb.Error.Code != "purchase_not_accepted" {
		t.Fatalf("sandbox refused: %d %+v", code, eb)
	}
	e.api.IAP.Apple.AllowSandbox = true
	var raw map[string]any
	if code := e.applePurchase("dev:kim", "k", e.chain.Sign(sb), &raw); code != 200 {
		t.Fatalf("sandbox allowed: %d", code)
	}
	if sub, _ := raw["subscription"].(map[string]any); sub == nil || sub["sandbox"] != true || raw["premium"] != true {
		t.Fatalf("sandbox not marked: %+v", raw)
	}
}

// Review #9: a purchase the server cannot accept because of its own configuration is
// not "invalid" (the app keeps the store transaction and retries).
func TestPurchaseVerdicts(t *testing.T) {
	e := setupIAP(t)
	now := time.Now()
	var eb errBody
	if code := e.applePurchase("dev:lee", "l", "x.y.z", &eb); code != 400 || eb.Error.Code != "invalid_purchase" {
		t.Fatalf("garbage: %d %+v", code, eb)
	}
	unknown := e.chain.Sign(iaptest.Transaction(testBundle, "9800", "9801", "solotube.premium.1m", now, now.AddDate(0, 1, 0)))
	if code := e.applePurchase("dev:lee", "l", unknown, &eb); code != 422 || eb.Error.Code != "purchase_not_accepted" {
		t.Fatalf("unknown product: %d %+v", code, eb)
	}
	if code := e.do("POST", "/v1/iap/google", "dev:lee", map[string]string{"product_id": "solotube.premium.1m", "purchase_token": "t"}, &eb); code != 422 ||
		eb.Error.Code != "purchase_not_accepted" {
		t.Fatalf("google unknown product: %d %+v", code, eb)
	}
	// Play no longer knows the token: a verdict about that purchase.
	if code := e.do("POST", "/v1/iap/google", "dev:lee", map[string]string{"product_id": product12, "purchase_token": "gone"}, &eb); code != 400 ||
		eb.Error.Code != "invalid_purchase" {
		t.Fatalf("unknown token: %d %+v", code, eb)
	}
}

// Review #9 (server side): a purchase linked to another account is still acknowledged
// with Play, so Play does not refund the account that owns it.
func TestGoogleOwnedElsewhereIsAcknowledged(t *testing.T) {
	e := setupIAP(t)
	mo := e.userID("dev:mo")
	sp := playSub("SUBSCRIPTION_STATE_ACTIVE", product12, time.Now().AddDate(1, 0, 0), mo.String())
	e.play.set("tok-o", sp)
	if code := e.do("POST", "/v1/iap/google", "dev:nia", map[string]string{"product_id": product12, "purchase_token": "tok-o"}, nil); code != 409 {
		t.Fatalf("claim by another account: %d", code)
	}
	if len(e.play.acked) != 1 {
		t.Fatalf("not acknowledged: %v", e.play.acked)
	}
	if ent := e.entitlement("dev:mo", "m"); !ent.Premium {
		t.Fatalf("owner: %+v", ent)
	}
}

// Review #17: a stored state whose period ended without a later store event reads as
// expired, not "renews on <a past date>".
func TestCurrentSubscriptionStatusAsOfNow(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	u := e.userID("dev:ola")
	past := time.Now().Add(-time.Hour)
	if _, err := e.st.SaveSubscription(ctx, store.Subscription{Platform: "google", OriginalID: "stale", ProductID: product6, Status: store.SubActive,
		ExpiresAt: &past, AutoRenew: true, StateAt: time.Now().Add(-2 * time.Hour)}, &u, nil); err != nil {
		t.Fatal(err)
	}
	sub, err := e.st.CurrentSubscription(ctx, u)
	if err != nil || sub.Status != store.SubExpired || sub.AutoRenew {
		t.Fatalf("current: %+v %v", sub, err)
	}
}

// Review #4: the notification record and the state it carries commit together.
func TestNotificationRecordedWithItsState(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	exp := time.Now().Add(time.Hour)
	// The save fails (here: a platform the table refuses): no record, so the store's
	// retry is processed.
	bad := store.Subscription{Platform: "nope", OriginalID: "n-1", ProductID: product6, Status: store.SubActive, ExpiresAt: &exp, StateAt: time.Now()}
	if _, _, err := e.st.SaveNotifiedSubscription(ctx, "apple", "note-1", "SUBSCRIBED", bad, nil); err == nil {
		t.Fatal("bad save succeeded")
	}
	if seen, err := e.st.NotificationSeen(ctx, "apple", "note-1"); err != nil || seen {
		t.Fatalf("failed notification recorded: %v %v", seen, err)
	}
	good := bad
	good.Platform = "apple"
	if _, fresh, err := e.st.SaveNotifiedSubscription(ctx, "apple", "note-1", "SUBSCRIBED", good, nil); err != nil || !fresh {
		t.Fatalf("retry: %v %v", fresh, err)
	}
	// Applied once: the redelivery changes nothing.
	later := good
	later.Status, later.StateAt = store.SubExpired, time.Now().Add(time.Minute)
	if _, fresh, err := e.st.SaveNotifiedSubscription(ctx, "apple", "note-1", "SUBSCRIBED", later, nil); err != nil || fresh {
		t.Fatalf("redelivery: %v %v", fresh, err)
	}
	if seen, _ := e.st.NotificationSeen(ctx, "apple", "note-1"); !seen {
		t.Fatal("not recorded")
	}
	var status string
	must(t, e.st.Pool.QueryRow(ctx, `SELECT status FROM subscriptions WHERE original_id = 'n-1'`).Scan(&status))
	if status != store.SubActive {
		t.Fatalf("redelivery applied: %s", status)
	}
}
