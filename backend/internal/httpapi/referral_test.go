package httpapi

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

type referralBody struct {
	Code              string `json:"code"`
	URL               string `json:"url"`
	Joined            int    `json:"joined"`
	Rewarded          int    `json:"rewarded"`
	Pending           int    `json:"pending"`
	BonusEarned       int    `json:"bonus_earned"`
	Reward            int    `json:"reward"`
	MaxRewarded       int    `json:"max_rewarded"`
	BonusTranslations int    `json:"bonus_translations"`
	CanRedeem         bool   `json:"can_redeem"`
	RedeemUntil       string `json:"redeem_until"`
	Friends           []struct {
		Name     string `json:"name"`
		Rewarded bool   `json:"rewarded"`
		Pending  bool   `json:"pending"`
	} `json:"friends"`
	Redeemed *struct {
		Code            string `json:"code"`
		InviterName     string `json:"inviter_name"`
		Bonus           int    `json:"bonus"`
		InviterRewarded bool   `json:"inviter_rewarded"`
	} `json:"redeemed"`
}

type redeemBody struct {
	Redeemed struct {
		Code            string `json:"code"`
		Bonus           int    `json:"bonus"`
		InviterRewarded bool   `json:"inviter_rewarded"`
		InviterName     string `json:"inviter_name"`
	} `json:"redeemed"`
	Already           bool `json:"already"`
	BonusTranslations int  `json:"bonus_translations"`
	Error             struct {
		Code string `json:"code"`
	} `json:"error"`
}

// doDev sends a request with an install id (X-Device-Id), like the app does.
func (e *env) doDev(method, path, token, device string, body, out any) int {
	e.t.Helper()
	var rd io.Reader
	if body != nil {
		b, _ := json.Marshal(body)
		rd = bytes.NewReader(b)
	}
	req, _ := http.NewRequest(method, e.srv.URL+path, rd)
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	if device != "" {
		req.Header.Set("X-Device-Id", device)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		e.t.Fatal(err)
	}
	defer resp.Body.Close()
	raw, _ := io.ReadAll(resp.Body)
	if out != nil && len(raw) > 0 {
		if err := json.Unmarshal(raw, out); err != nil {
			e.t.Fatalf("%s %s: decode %q: %v", method, path, raw, err)
		}
	}
	return resp.StatusCode
}

// user makes the account for a dev token (and a display name) and returns its id.
// doOwn is do() from the caller's own phone: every test account has its own install id,
// so the anti-abuse device checks see separate devices (do() shares one test device).
func (e *env) doOwn(method, path, token string, body any, out any) int {
	e.t.Helper()
	return e.doFrom("phone-"+token, method, path, token, body, out)
}

func (e *env) user(token, name string) uuid.UUID {
	e.t.Helper()
	if code := e.doOwn("PATCH", "/v1/me", token, map[string]any{"display_name": name}, nil); code != 200 {
		e.t.Fatalf("create %s: %d", token, code)
	}
	id, err := e.st.UserIDByFirebaseUID(context.Background(), token)
	must(e.t, err)
	return id
}

func (e *env) bonus(id uuid.UUID) int {
	e.t.Helper()
	n, err := e.st.BonusTranslations(context.Background(), id)
	must(e.t, err)
	return n
}

func (e *env) redeem(token, device, code string) (int, redeemBody) {
	e.t.Helper()
	var out redeemBody
	status := e.doDev("POST", "/v1/referral/redeem", token, device, map[string]string{"code": code}, &out)
	return status, out
}

func TestReferralCodeAndRedeem(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	e.api.Cfg.ShareBaseURL = "https://solo.test"
	alice := e.user("dev:alice", "Alice Nguyen")

	// Guests have no invite link and cannot claim one.
	if code := e.doOwn("GET", "/v1/referral", "dev:anon-1", nil, nil); code != 403 {
		t.Fatalf("guest referral: %d", code)
	}
	if code, out := e.redeem("dev:anon-1", "dev-g", "ABCDEFG"); code != 403 || out.Error.Code != "sign_in_required" {
		t.Fatalf("guest redeem: %d %+v", code, out)
	}

	var ref referralBody
	if code := e.doOwn("GET", "/v1/referral", "dev:alice", nil, &ref); code != 200 || len(ref.Code) != store.ReferralCodeLen || ref.URL != "https://solo.test/i/"+ref.Code {
		t.Fatalf("referral: %d %+v", code, ref)
	}
	if ref.Joined != 0 || ref.Reward != 100 || ref.MaxRewarded != 50 || !ref.CanRedeem || ref.RedeemUntil == "" || ref.Redeemed != nil || len(ref.Friends) != 0 {
		t.Fatalf("fresh referral: %+v", ref)
	}
	var again referralBody
	if e.doOwn("GET", "/v1/referral", "dev:alice", nil, &again); again.Code != ref.Code {
		t.Fatalf("code changed: %s -> %s", ref.Code, again.Code)
	}
	code := ref.Code

	// A new account claims it (typed in lower case with a dash): +100 each.
	bob := e.user("dev:bob", "Bob Tran")
	typed := strings.ToLower(code[:3]) + "-" + strings.ToLower(code[3:])
	status, out := e.redeem("dev:bob", "dev-bob", typed)
	if status != 200 || out.Already || out.Redeemed.Code != code || out.Redeemed.Bonus != 100 || !out.Redeemed.InviterRewarded ||
		out.Redeemed.InviterName != "Alice Nguyen" || out.BonusTranslations != 100 {
		t.Fatalf("redeem: %d %+v", status, out)
	}
	// The inviter's +100 waits until Bob really uses the app.
	if e.bonus(alice) != 0 || e.bonus(bob) != 100 {
		t.Fatalf("bonuses: alice %d bob %d", e.bonus(alice), e.bonus(bob))
	}
	// Retrying is harmless.
	if status, out := e.redeem("dev:bob", "dev-bob", code); status != 200 || !out.Already || out.BonusTranslations != 100 {
		t.Fatalf("retry: %d %+v", status, out)
	}
	if e.bonus(alice) != 0 || e.bonus(bob) != 100 {
		t.Fatalf("retry granted again: alice %d bob %d", e.bonus(alice), e.bonus(bob))
	}

	// Another code on an account that already claimed one.
	carol := e.user("dev:carol", "Carol")
	var cref referralBody
	e.doOwn("GET", "/v1/referral", "dev:carol", nil, &cref)
	if status, out := e.redeem("dev:bob", "dev-bob", cref.Code); status != 409 || out.Error.Code != "already_redeemed" {
		t.Fatalf("second code: %d %+v", status, out)
	}
	// Own code, unknown code, garbage.
	if status, out := e.redeem("dev:carol", "dev-carol", cref.Code); status != 409 || out.Error.Code != "own_code" {
		t.Fatalf("own code: %d %+v", status, out)
	}
	for _, c := range []string{"ZZZZZZZ", "<script>", ""} {
		if status, out := e.redeem("dev:carol", "dev-carol", c); status != 404 || out.Error.Code != "unknown_code" {
			t.Fatalf("unknown code %q: %d %+v", c, status, out)
		}
	}
	// The inviter cannot claim the code of a friend who joined with theirs.
	var bref referralBody
	e.doOwn("GET", "/v1/referral", "dev:bob", nil, &bref)
	if status, out := e.redeem("dev:alice", "dev-alice", bref.Code); status != 409 || out.Error.Code != "reciprocal" {
		t.Fatalf("reciprocal: %d %+v", status, out)
	}
	// Only new accounts.
	e.user("dev:dave", "Dave")
	_, err := e.st.Pool.Exec(ctx, `UPDATE users SET created_at = now() - interval '8 days' WHERE firebase_uid = 'dev:dave'`)
	must(t, err)
	if status, out := e.redeem("dev:dave", "dev-dave", code); status != 409 || out.Error.Code != "too_late" {
		t.Fatalf("old account: %d %+v", status, out)
	}
	var dref referralBody
	if e.doOwn("GET", "/v1/referral", "dev:dave", nil, &dref); dref.CanRedeem || dref.RedeemUntil != "" {
		t.Fatalf("old account can redeem: %+v", dref)
	}

	// Same device as the inviter: the claiming install, or any install both accounts used.
	must(t, e.st.TouchDevice(ctx, alice, "dev-alice-phone", "ios", "", "1"))
	e.user("dev:erin", "Erin")
	if status, out := e.redeem("dev:erin", "dev-alice-phone", code); status != 409 || out.Error.Code != "same_device" {
		t.Fatalf("inviter's device: %d %+v", status, out)
	}
	erin, _ := e.st.UserIDByFirebaseUID(ctx, "dev:erin")
	must(t, e.st.TouchDevice(ctx, erin, "dev-shared-tablet", "android", "", "1"))
	must(t, e.st.TouchDevice(ctx, alice, "dev-shared-tablet", "android", "", "1"))
	if status, out := e.redeem("dev:erin", "dev-erin-phone", code); status != 409 || out.Error.Code != "same_device" {
		t.Fatalf("shared device: %d %+v", status, out)
	}
	// One claim per device: a second new account on Bob's phone gets nothing.
	e.user("dev:frank", "Frank")
	if status, out := e.redeem("dev:frank", "dev-bob", code); status != 409 || out.Error.Code != "device_used" {
		t.Fatalf("device reused: %d %+v", status, out)
	}
	if e.bonus(alice) != 0 {
		t.Fatalf("refused claims paid the inviter: %d", e.bonus(alice))
	}

	// The inviter's screen (Bob has watched enough by now: the reward is released).
	e.active(bob)
	if code := e.doOwn("GET", "/v1/referral", "dev:alice", nil, &ref); code != 200 || ref.Joined != 1 || ref.Rewarded != 1 || ref.BonusEarned != 100 ||
		ref.BonusTranslations != 100 || len(ref.Friends) != 1 || ref.Friends[0].Name != "Bob Tran" || !ref.Friends[0].Rewarded {
		t.Fatalf("inviter view: %d %+v", code, ref)
	}
	// The invitee's screen.
	if code := e.doOwn("GET", "/v1/referral", "dev:bob", nil, &bref); code != 200 || bref.Redeemed == nil || bref.Redeemed.Code != ref.Code ||
		bref.Redeemed.InviterName != "Alice Nguyen" || bref.CanRedeem {
		t.Fatalf("invitee view: %d %+v", code, bref)
	}
	_ = carol
}

func TestReferralCapAndConcurrency(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	alice := e.user("dev:alice", "Alice")
	var ref referralBody
	e.doOwn("GET", "/v1/referral", "dev:alice", nil, &ref)

	// Many parallel claims by one new account: exactly one grant.
	gina := e.user("dev:gina", "Gina")
	var wg sync.WaitGroup
	statuses := make([]int, 8) // under the 10/hour limit
	for i := range statuses {
		wg.Add(1)
		go func() {
			defer wg.Done()
			statuses[i], _ = e.redeem("dev:gina", "dev-gina", ref.Code)
		}()
	}
	wg.Wait()
	for i, s := range statuses {
		if s != 200 {
			t.Fatalf("parallel claim %d: %d", i, s)
		}
	}
	e.active(gina)
	if _, _, err := e.st.ReleaseReferralRewards(ctx, &alice, time.Now(), 10); err != nil || e.bonus(gina) != 100 || e.bonus(alice) != 100 {
		t.Fatalf("parallel claims: gina %d alice %d %v", e.bonus(gina), e.bonus(alice), err)
	}

	// Two new accounts claiming each other's codes at the same time never deadlock.
	e.user("dev:p1", "P1")
	e.user("dev:p2", "P2")
	var r1, r2 referralBody
	e.doOwn("GET", "/v1/referral", "dev:p1", nil, &r1)
	e.doOwn("GET", "/v1/referral", "dev:p2", nil, &r2)
	var s1, s2 int
	wg.Add(2)
	go func() { defer wg.Done(); s1, _ = e.redeem("dev:p1", "dev-p1", r2.Code) }()
	go func() { defer wg.Done(); s2, _ = e.redeem("dev:p2", "dev-p2", r1.Code) }()
	wg.Wait()
	if !(s1 == 200 && s2 == 409 || s1 == 409 && s2 == 200) {
		t.Fatalf("mutual claims: %d %d", s1, s2)
	}

	// Past the cap the friend still gets the bonus; the inviter does not.
	_, err := e.st.Pool.Exec(ctx, `UPDATE referral_codes SET rewarded = $2 WHERE user_id = $1`, alice, store.ReferralMaxRewarded)
	must(t, err)
	hana := e.user("dev:hana", "Hana")
	status, out := e.redeem("dev:hana", "dev-hana", ref.Code)
	if status != 200 || out.Redeemed.InviterRewarded || e.bonus(hana) != 100 || e.bonus(alice) != 100 {
		t.Fatalf("past cap: %d %+v alice %d hana %d", status, out, e.bonus(alice), e.bonus(hana))
	}
	if e.doOwn("GET", "/v1/referral", "dev:alice", nil, &ref); ref.Joined != 2 || ref.Rewarded != store.ReferralMaxRewarded || len(ref.Friends) != 2 ||
		ref.Friends[0].Name != "Hana" || ref.Friends[0].Rewarded {
		t.Fatalf("capped view: %+v", ref)
	}

	// A deleted inviter's code stops working; the claim record (device) stays.
	if code := e.doOwn("DELETE", "/v1/me", "dev:alice", nil, nil); code != 204 {
		t.Fatalf("delete: %d", code)
	}
	e.user("dev:ivan", "Ivan")
	if status, out := e.redeem("dev:ivan", "dev-ivan", ref.Code); status != 404 || out.Error.Code != "unknown_code" {
		t.Fatalf("deleted inviter: %d %+v", status, out)
	}
	var n int
	must(t, e.st.Pool.QueryRow(ctx, `SELECT count(*) FROM referral_redemptions WHERE device_id IN ('dev-gina', 'dev-hana')`).Scan(&n))
	if n != 2 {
		t.Fatalf("claims kept after delete: %d", n)
	}
}

func TestReferralRedeemRateLimit(t *testing.T) {
	e := setup(t)
	e.user("dev:zed", "Zed")
	for i := range 10 {
		if status, _ := e.redeem("dev:zed", "dev-zed", "NOPE234"); status != 404 {
			t.Fatalf("try %d: %d", i, status)
		}
	}
	if status, _ := e.redeem("dev:zed", "dev-zed", "NOPE234"); status != 429 {
		t.Fatalf("11th guess: %d", status)
	}
}

func TestNormalizeInviteCode(t *testing.T) {
	for in, want := range map[string]string{
		"abc-d23": "ABCD23", " ab cd 23 ": "ABCD23", "ABCDEFG": "ABCDEFG", "ab": "", "abc$def": "", "": "",
		"ABCDEFGHJKLMNPQRS": "", // 17 characters
	} {
		if got := store.NormalizeInviteCode(in); got != want {
			t.Errorf("NormalizeInviteCode(%q) = %q, want %q", in, got, want)
		}
	}
}

// redeemFrom claims code from device at client IP ip (through a trusted proxy).
func (e *env) redeemFrom(token, device, ip, code string) (int, redeemBody) {
	e.t.Helper()
	b, _ := json.Marshal(map[string]string{"code": code})
	req, _ := http.NewRequest("POST", e.srv.URL+"/v1/referral/redeem", bytes.NewReader(b))
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	if device != "" {
		req.Header.Set("X-Device-Id", device)
	}
	req.Header.Set("CF-Connecting-IP", ip)
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		e.t.Fatal(err)
	}
	defer resp.Body.Close()
	var out redeemBody
	raw, _ := io.ReadAll(resp.Body)
	if len(raw) > 0 {
		must(e.t, json.Unmarshal(raw, &out))
	}
	return resp.StatusCode, out
}

// active gives an account the activity that releases its inviter's reward.
func (e *env) active(id uuid.UUID) {
	e.t.Helper()
	_, err := e.st.Pool.Exec(context.Background(), `INSERT INTO watch_days (user_id, day, watch_sec) VALUES ($1, current_date, $2)`,
		id, store.ReferralActiveWatchSec)
	must(e.t, err)
}

// Review #11: invite farming. Claims need an install id; the inviter's +100 waits until
// the friend really uses the app; one inviter reward per IP per day and a daily cap.
func TestReferralAntiAbuse(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	_, lo, _ := net.ParseCIDR("127.0.0.0/8")
	e.api.Cfg.TrustedProxies = []*net.IPNet{lo}
	alice := e.user("dev:alice", "Alice")
	var ref referralBody
	e.doOwn("GET", "/v1/referral", "dev:alice", nil, &ref)

	// No install id: refused.
	e.user("dev:nodev", "No Device")
	if status, out := e.redeemFrom("dev:nodev", "", "10.0.0.9", ref.Code); status != 400 || out.Error.Code != "device_required" {
		t.Fatalf("no device: %d %+v", status, out)
	}

	// The friend gets +100 at once; the inviter's is pending.
	bob := e.user("dev:bob", "Bob")
	status, out := e.redeemFrom("dev:bob", "dev-bob", "10.0.0.1", ref.Code)
	if status != 200 || !out.Redeemed.InviterRewarded || e.bonus(bob) != 100 || e.bonus(alice) != 0 {
		t.Fatalf("redeem: %d %+v bob %d alice %d", status, out, e.bonus(bob), e.bonus(alice))
	}
	if e.doOwn("GET", "/v1/referral", "dev:alice", nil, &ref); ref.Pending != 1 || ref.Rewarded != 0 || len(ref.Friends) != 1 || !ref.Friends[0].Pending {
		t.Fatalf("pending view: %+v", ref)
	}
	// Bob watches 10 minutes: the inviter's screen releases the reward.
	e.active(bob)
	if e.doOwn("GET", "/v1/referral", "dev:alice", nil, &ref); ref.Pending != 0 || ref.Rewarded != 1 || ref.BonusTranslations != 100 ||
		ref.Friends[0].Pending || !ref.Friends[0].Rewarded {
		t.Fatalf("released view: %+v", ref)
	}
	if e.doOwn("GET", "/v1/referral", "dev:alice", nil, &ref); e.bonus(alice) != 100 {
		t.Fatalf("paid twice: %d", e.bonus(alice))
	}

	// A second friend from the same IP within a day: the friend's +100 only.
	carol := e.user("dev:carol", "Carol")
	if status, out := e.redeemFrom("dev:carol", "dev-carol", "10.0.0.1", ref.Code); status != 200 || out.Redeemed.InviterRewarded || e.bonus(carol) != 100 {
		t.Fatalf("same IP: %d %+v", status, out)
	}

	// Daily cap per inviter (pending and paid count).
	for i := range store.ReferralMaxPerDay + 1 {
		tok := fmt.Sprintf("dev:f%02d", i)
		id := e.user(tok, "Friend")
		status, out := e.redeemFrom(tok, "dev-"+tok, fmt.Sprintf("10.1.0.%d", i+1), ref.Code)
		rewarded := i < store.ReferralMaxPerDay-1 // Bob counts toward today's cap
		if status != 200 || out.Redeemed.InviterRewarded != rewarded || e.bonus(id) != 100 {
			t.Fatalf("friend %d: %d %+v", i, status, out)
		}
	}

	// The hourly job pays friends who became active (saved words), and lets rewards
	// of friends who never did expire.
	f0, _ := e.st.UserIDByFirebaseUID(ctx, "dev:f00")
	for _, w := range []string{"one", "two", "three"} {
		_, err := e.st.Pool.Exec(ctx, `INSERT INTO user_words (user_id, lemma) VALUES ($1, $2)`, f0, w)
		must(t, err)
	}
	_, err := e.st.Pool.Exec(ctx, `UPDATE referral_redemptions SET created_at = now() - interval '31 days'
		WHERE invitee_id = (SELECT id FROM users WHERE firebase_uid = 'dev:f01')`)
	must(t, err)
	paid, expired, err := e.st.ReleaseReferralRewards(ctx, nil, time.Now(), 100)
	if err != nil || paid != 1 || expired != 1 {
		t.Fatalf("release job: paid %d expired %d %v", paid, expired, err)
	}
	if e.bonus(alice) != 200 {
		t.Fatalf("alice after job: %d", e.bonus(alice))
	}
	if e.doOwn("GET", "/v1/referral", "dev:alice", nil, &ref); ref.Rewarded != 2 || ref.Pending != store.ReferralMaxPerDay-3 {
		t.Fatalf("after job: %+v", ref)
	}
}
