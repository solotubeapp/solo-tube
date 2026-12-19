package iap

import (
	"strings"
	"testing"
)

func TestPinnedRootRefusesOtherCertificates(t *testing.T) {
	panics := func(name, pemText, pin, want string) {
		t.Helper()
		defer func() {
			r := recover()
			if r == nil || !strings.Contains(strings.ToLower(fmtAny(r)), want) {
				t.Errorf("%s: recovered %v", name, r)
			}
		}()
		pinnedRoot(pemText, pin)
	}
	panics("not PEM", "nope", appleRootG3SHA256, "not pem")
	panics("other pin", appleRootG3PEM, strings.Repeat("0", 64), "pinned fingerprint")
	// A PEM block that hashes to its pin but is not a certificate.
	junk := "-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n"
	panics("not a certificate", junk, "709e80c88487a2411e1ee4dfb9f22a861492d20c4765150c0c794abd70f8147c", "x509")
}

func fmtAny(v any) string {
	if e, ok := v.(error); ok {
		return e.Error()
	}
	s, _ := v.(string)
	return s
}
