package youtube

import (
	"testing"
	"time"
)

func TestParseDuration(t *testing.T) {
	cases := map[string]time.Duration{
		"PT59S":    59 * time.Second,
		"PT1M":     time.Minute,
		"PT12M34S": 12*time.Minute + 34*time.Second,
		"PT1H2M3S": time.Hour + 2*time.Minute + 3*time.Second,
		"P1DT1S":   24*time.Hour + time.Second,
		"P0D":      0,
		"garbage":  0,
		"":         0,
	}
	for in, want := range cases {
		if got := ParseDuration(in); got != want {
			t.Errorf("ParseDuration(%q) = %v, want %v", in, got, want)
		}
	}
}

func TestEligibility(t *testing.T) {
	ok := Video{Duration: 10 * time.Minute, Embeddable: true, PrivacyStatus: "public", LiveContent: "none", AudioLanguage: "en-US"}
	max := 40 * time.Minute
	if good, why := Eligibility(ok, max); !good {
		t.Fatalf("good video rejected: %s", why)
	}
	mut := func(f func(*Video)) Video { v := ok; f(&v); return v }
	bad := map[string]Video{
		"short":      mut(func(v *Video) { v.Duration = 60 * time.Second }),
		"too long":   mut(func(v *Video) { v.Duration = 41 * time.Minute }),
		"no embed":   mut(func(v *Video) { v.Embeddable = false }),
		"unlisted":   mut(func(v *Video) { v.PrivacyStatus = "unlisted" }),
		"live":       mut(func(v *Video) { v.LiveContent = "live" }),
		"was live":   mut(func(v *Video) { v.WasLive = true }),
		"kids":       mut(func(v *Video) { v.MadeForKids = true }),
		"vietnamese": mut(func(v *Video) { v.AudioLanguage = "vi" }),
		"default fr": mut(func(v *Video) { v.AudioLanguage = ""; v.DefaultLanguage = "fr" }),
	}
	for name, v := range bad {
		if good, _ := Eligibility(v, max); good {
			t.Errorf("%s: should be rejected", name)
		}
	}
	if good, _ := Eligibility(mut(func(v *Video) { v.AudioLanguage = ""; v.DefaultLanguage = "" }), max); !good {
		t.Errorf("undeclared language should be accepted (STT checks it later)")
	}
}
