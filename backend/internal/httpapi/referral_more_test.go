package httpapi

import (
	"testing"
)

func TestReferralStoreFailures(t *testing.T) {
	e := setup(t)
	const tok = "dev:reffail"
	e.user(tok, "Ref Fail")
	for _, c := range []struct{ name, table, like string }{
		{"release and code", "referral_codes", ""},
		{"release only", "referral_redemptions", "%r.created_at < $2 AS lapsed%"},
		{"friends", "referral_redemptions", "%WHERE r.inviter_id = $1%"},
		{"bonus", "users", "%SELECT bonus_translations FROM users%"},
		{"redemption", "referral_redemptions", "%WHERE r.invitee_id = $1%"},
	} {
		t.Run(c.name, func(t *testing.T) {
			if c.like != "" {
				defer e.failQuery(c.table, c.like)()
			} else {
				e.exec(`ALTER TABLE ` + c.table + ` RENAME TO ` + c.table + `_gone`)
				defer e.exec(`ALTER TABLE ` + c.table + `_gone RENAME TO ` + c.table)
			}
			code, _, b := e.raw("GET", "/v1/referral", tok, "", nil)
			if c.name == "release only" {
				// Paying rewards is best effort: the screen still loads.
				if code != 200 {
					t.Fatalf("%d %s", code, b)
				}
				return
			}
			if code != 500 || errCode(b) != "internal" {
				t.Fatalf("%d %s", code, b)
			}
		})
	}
}

func TestRedeemFailures(t *testing.T) {
	e := setup(t)
	e.user("dev:inviter", "Inviter")
	var ref referralBody
	e.doOwn("GET", "/v1/referral", "dev:inviter", nil, &ref)
	e.user("dev:invitee", "Invitee")
	if code, _, b := e.raw("POST", "/v1/referral/redeem", "dev:invitee", `{"code":`, nil); code != 400 || errCode(b) != "bad_request" {
		t.Fatalf("malformed: %d %s", code, b)
	}
	restore := e.failQuery("users", "%SELECT bonus_translations FROM users%")
	defer restore()
	if code, _, b := e.raw("POST", "/v1/referral/redeem", "dev:invitee", `{"code":"`+ref.Code+`"}`, map[string]string{"X-Device-Id": "dev-invitee"}); code != 500 || errCode(b) != "internal" {
		t.Fatalf("bonus after redeem: %d %s", code, b)
	}
}
