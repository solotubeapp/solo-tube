package httpapi

import (
	"context"
	"strings"
	"testing"

	"github.com/solotubeapp/solo-tube/backend/internal/auth"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// mailVerifier accepts "mail:<uid>:<email>" tokens: a verified email sign-in, so two
// sign-in methods (two Firebase uids) can reach one account. Other tokens are dev tokens.
type mailVerifier struct{}

func (mailVerifier) Verify(ctx context.Context, token string) (store.Identity, error) {
	if rest, ok := strings.CutPrefix(token, "mail:"); ok {
		uid, email, _ := strings.Cut(rest, ":")
		return store.Identity{FirebaseUID: uid, Email: email, Provider: "google.com"}, nil
	}
	return auth.DevVerifier{}.Verify(ctx, token)
}

// Deleting an account reached through a second sign-in method removes both Firebase users.
func TestDeleteAccountWithTwoSignIns(t *testing.T) {
	e := setup(t)
	e.api.Verifier = mailVerifier{}
	accts := &fakeAccounts{}
	e.api.Accounts = accts
	first, second := "mail:uid-first:lan@example.com", "mail:uid-second:lan@example.com"
	if code := e.do("GET", "/v1/me", first, nil, nil); code != 200 {
		t.Fatalf("first sign-in: %d", code)
	}
	if code := e.do("DELETE", "/v1/me", second, nil, nil); code != 204 {
		t.Fatalf("delete: %d", code)
	}
	if len(accts.deleted) != 2 || accts.deleted[0] != "uid-second" || accts.deleted[1] != "uid-first" {
		t.Fatalf("firebase users deleted: %v", accts.deleted)
	}
}

func TestDeleteAccountFailures(t *testing.T) {
	e := setup(t)
	ctx := context.Background()
	apple := &fakeAppleRevoke{}
	e.api.AppleRevoke = apple
	const tok = "dev:delfail"
	id := e.userID(tok)
	e.exec(`UPDATE users SET auth_providers = ARRAY['apple.com'] WHERE id = $1`, id)

	if code, _, b := e.raw("DELETE", "/v1/me", tok, `{"apple_authorization_code":"`+strings.Repeat("c", 9<<10)+`"}`, nil); code != 400 || errCode(b) != "bad_request" {
		t.Fatalf("large body: %d %s", code, b)
	}

	// Apple revoked, then our data cannot be deleted: the retry needs no new code.
	restore := e.failWrites("users", "DELETE")
	if code, _, b := e.raw("DELETE", "/v1/me", tok, `{"apple_authorization_code":"c1"}`, nil); code != 500 || errCode(b) != "delete_failed" {
		t.Fatalf("data delete fails: %d %s", code, b)
	}
	if !e.userExists(tok) {
		t.Fatal("account gone after a failed delete")
	}
	restore()
	if code := e.do("DELETE", "/v1/me", tok, nil, nil); code != 204 {
		t.Fatalf("retry without a code: %d", code)
	}
	if len(apple.codes) != 1 || e.userExists(tok) {
		t.Fatalf("apple codes %v, exists %v", apple.codes, e.userExists(tok))
	}

	// Redis cannot remember the revocation: logged, the deletion goes on.
	const other = "dev:delredis"
	e.exec(`UPDATE users SET auth_providers = ARRAY['apple.com'] WHERE id = $1`, e.userID(other))
	e.rdb.AddHook(failRedis("set", "acctdel:apple:"))
	if code := e.do("DELETE", "/v1/me", other, map[string]string{"apple_authorization_code": "c2"}, nil); code != 204 {
		t.Fatalf("flag not stored: %d", code)
	}
	if n, _ := e.rdb.Exists(ctx, "acctdel:apple:"+other).Result(); n != 0 {
		t.Fatal("flag stored")
	}
}
