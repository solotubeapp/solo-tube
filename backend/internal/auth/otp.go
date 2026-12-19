package auth

import (
	"context"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"errors"
	"fmt"
	"log/slog"
	"math/big"
	"net/mail"
	"net/smtp"
	"strings"
	"time"

	"github.com/redis/go-redis/v9"

	"github.com/solotubeapp/solo-tube/backend/internal/ids"
	"github.com/solotubeapp/solo-tube/backend/internal/ratelimit"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// OTP rules: 6 digits, valid 10 minutes, at most 5 wrong guesses per code. Sends are
// capped per address and per IP, by the hour and by the day, and wrong guesses lock the
// address (and, for many, the IP) out for longer and longer: a 6-digit code must not be
// guessable by asking for code after code.
const (
	otpTTL         = 10 * time.Minute
	otpMaxAttempts = 5

	otpSendsPerHourEmail = 5
	otpSendsPerDayEmail  = 10
	otpSendsPerHourIP    = 5
	otpSendsPerDayIP     = 20

	// Wrong guesses are counted over a day. An address is first locked at 8 (more than
	// one used-up code), then again every 4 more; an IP at 30, then every 10 more.
	// Each lock is 4x the previous one: 15 min, 1 h, 4 h, 16 h, then 24 h.
	otpFailWindow      = 24 * time.Hour
	otpEmailLockAt     = 8
	otpEmailLockEvery  = 4
	otpIPLockAt        = 30
	otpIPLockEvery     = 10
	otpFirstLock       = 15 * time.Minute
	otpMaxLock         = 24 * time.Hour
	otpLockGrowthPower = 4
)

// Errors returned by the OTP flow.
var (
	ErrRateLimited = errors.New("too many codes requested, try again later")
	ErrBadEmail    = errors.New("invalid email address")
	ErrCodeInvalid = errors.New("code is wrong or expired")
)

// LockedError is returned while an address or IP is locked out after too many wrong
// codes. Nothing is sent or checked until RetryAfter has passed.
type LockedError struct{ RetryAfter time.Duration }

func (e *LockedError) Error() string {
	return fmt.Sprintf("too many wrong codes, try again in %s", e.RetryAfter.Round(time.Minute))
}

// lockDuration is how long the fails-th wrong guess locks for (0: no lock), given the
// count of the first lock and the step between later ones.
func lockDuration(fails, at, every int64) time.Duration {
	if fails < at || (fails-at)%every != 0 {
		return 0
	}
	d := otpFirstLock
	for k := (fails - at) / every; k > 0 && d < otpMaxLock; k-- {
		d *= otpLockGrowthPower
	}
	return min(d, otpMaxLock)
}

// Mailer sends the code email.
type Mailer interface {
	SendCode(ctx context.Context, to, code string) error
}

// OTP runs the email code flow.
type OTP struct {
	Store  *store.Store
	Redis  *redis.Client
	Mailer Mailer
	Minter interface {
		CustomTokenWithEmail(ctx context.Context, uid, email string) (string, error)
	}
	Secret []byte // HMAC key for stored code hashes
}

// NormalizeEmail validates and lower-cases an address.
func NormalizeEmail(s string) (string, error) {
	a, err := mail.ParseAddress(strings.TrimSpace(s))
	if err != nil || !strings.Contains(a.Address, ".") || len(a.Address) > 254 {
		return "", ErrBadEmail
	}
	return strings.ToLower(a.Address), nil
}

// Request generates and emails a new code.
func (o *OTP) Request(ctx context.Context, email, ip string) error {
	email, err := NormalizeEmail(email)
	if err != nil {
		return err
	}
	if err := o.checkLocks(ctx, email, ip); err != nil {
		return err
	}
	limits := []struct {
		key string
		max int64
		ttl time.Duration
	}{
		{"otp:rl:email:" + email, otpSendsPerHourEmail, time.Hour},
		{"otp:rl:ip:" + ip, otpSendsPerHourIP, time.Hour},
		{"otp:rl:d:email:" + email, otpSendsPerDayEmail, 24 * time.Hour},
		{"otp:rl:d:ip:" + ip, otpSendsPerDayIP, 24 * time.Hour},
	}
	for _, l := range limits {
		n, err := ratelimit.Incr(ctx, o.Redis, l.key, l.ttl)
		if err != nil {
			return err
		}
		if n > l.max {
			return ErrRateLimited
		}
	}
	// crypto/rand.Reader never fails (Go 1.24+ aborts the process instead), so neither can rand.Int.
	n, _ := rand.Int(rand.Reader, big.NewInt(1_000_000))
	code := fmt.Sprintf("%06d", n.Int64())
	if err := o.Store.SaveOTP(ctx, email, o.hash(email, code), time.Now().Add(otpTTL)); err != nil {
		return err
	}
	return o.Mailer.SendCode(ctx, email, code)
}

// Verify checks the code and returns a Firebase custom token for the account with that
// email. ip is the caller's address (wrong guesses count against it too).
func (o *OTP) Verify(ctx context.Context, email, code, ip string) (string, error) {
	email, err := NormalizeEmail(email)
	if err != nil {
		return "", err
	}
	if err := o.checkLocks(ctx, email, ip); err != nil {
		return "", err
	}
	code = strings.TrimSpace(code)
	ok, err := o.Store.CheckOTP(ctx, email, o.hash(email, code), otpMaxAttempts)
	if err != nil {
		return "", err
	}
	if !ok {
		if err := o.recordFailure(ctx, email, ip); err != nil {
			return "", err
		}
		return "", ErrCodeInvalid
	}
	o.Redis.Del(ctx, "otp:fail:email:"+email)
	// Reuse the Firebase user that already owns this email (e.g. signed in with Google before).
	uid, err := o.Store.FirebaseUIDByEmail(ctx, email)
	if errors.Is(err, store.ErrNotFound) {
		uid = "email:" + ids.New().String()
	} else if err != nil {
		return "", err
	}
	return o.Minter.CustomTokenWithEmail(ctx, uid, email)
}

// checkLocks returns a *LockedError while the address or the IP is locked out.
func (o *OTP) checkLocks(ctx context.Context, email, ip string) error {
	for _, key := range []string{"otp:lock:email:" + email, "otp:lock:ip:" + ip} {
		ttl, err := o.Redis.PTTL(ctx, key).Result()
		if err != nil {
			return err
		}
		if ttl > 0 {
			return &LockedError{RetryAfter: ttl}
		}
	}
	return nil
}

// recordFailure counts a wrong guess against the address and the IP and locks either
// out when it reaches its next threshold.
func (o *OTP) recordFailure(ctx context.Context, email, ip string) error {
	for _, f := range []struct {
		id        string
		at, every int64
	}{{"email:" + email, otpEmailLockAt, otpEmailLockEvery}, {"ip:" + ip, otpIPLockAt, otpIPLockEvery}} {
		n, err := ratelimit.Incr(ctx, o.Redis, "otp:fail:"+f.id, otpFailWindow)
		if err != nil {
			return err
		}
		if d := lockDuration(n, f.at, f.every); d > 0 {
			if err := o.Redis.Set(ctx, "otp:lock:"+f.id, 1, d).Err(); err != nil {
				return err
			}
		}
	}
	return nil
}

func (o *OTP) hash(email, code string) []byte {
	m := hmac.New(sha256.New, o.Secret)
	m.Write([]byte(email + "|" + code))
	return m.Sum(nil)
}

// LogMailer only logs the code (development).
type LogMailer struct{ Log *slog.Logger }

// SendCode implements Mailer.
func (l LogMailer) SendCode(_ context.Context, to, code string) error {
	l.Log.Warn("DEV: email code not sent, SMTP not configured", "to", to, "code", code)
	return nil
}

// SMTPMailer sends through an SMTP relay with STARTTLS.
type SMTPMailer struct {
	Host, User, Password, From string
	Port                       int
}

// SendCode implements Mailer.
func (m SMTPMailer) SendCode(_ context.Context, to, code string) error {
	from, err := mail.ParseAddress(m.From)
	if err != nil {
		return err
	}
	msg := strings.Join([]string{
		"From: " + m.From,
		"To: " + to,
		"Subject: " + code + " is your Solo Tube code",
		"MIME-Version: 1.0",
		"Content-Type: text/plain; charset=UTF-8",
		"",
		"Your Solo Tube sign-in code is " + code + ".",
		"It expires in 10 minutes. If you didn't ask for it, you can ignore this email.",
	}, "\r\n")
	auth := smtp.PlainAuth("", m.User, m.Password, m.Host)
	return smtp.SendMail(fmt.Sprintf("%s:%d", m.Host, m.Port), auth, from.Address, []string{to}, []byte(msg))
}
