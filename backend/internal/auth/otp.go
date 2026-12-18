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
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// OTP rules from the plan: 6 digits, valid 10 minutes, at most 5 sends per hour per
// email and per IP, at most 5 wrong guesses per code.
const (
	otpTTL         = 10 * time.Minute
	otpSendsPerHr  = 5
	otpMaxAttempts = 5
)

// Errors returned by the OTP flow.
var (
	ErrRateLimited = errors.New("too many codes requested, try again later")
	ErrBadEmail    = errors.New("invalid email address")
	ErrCodeInvalid = errors.New("code is wrong or expired")
)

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
	for _, key := range []string{"otp:rl:email:" + email, "otp:rl:ip:" + ip} {
		n, err := o.Redis.Incr(ctx, key).Result()
		if err != nil {
			return err
		}
		if n == 1 {
			o.Redis.Expire(ctx, key, time.Hour)
		}
		if n > otpSendsPerHr {
			return ErrRateLimited
		}
	}
	n, err := rand.Int(rand.Reader, big.NewInt(1_000_000))
	if err != nil {
		return err
	}
	code := fmt.Sprintf("%06d", n.Int64())
	if err := o.Store.SaveOTP(ctx, email, o.hash(email, code), time.Now().Add(otpTTL)); err != nil {
		return err
	}
	return o.Mailer.SendCode(ctx, email, code)
}

// Verify checks the code and returns a Firebase custom token for the account with that email.
func (o *OTP) Verify(ctx context.Context, email, code string) (string, error) {
	email, err := NormalizeEmail(email)
	if err != nil {
		return "", err
	}
	code = strings.TrimSpace(code)
	ok, err := o.Store.CheckOTP(ctx, email, o.hash(email, code), otpMaxAttempts)
	if err != nil {
		return "", err
	}
	if !ok {
		return "", ErrCodeInvalid
	}
	// Reuse the Firebase user that already owns this email (e.g. signed in with Google before).
	uid, err := o.Store.FirebaseUIDByEmail(ctx, email)
	if errors.Is(err, store.ErrNotFound) {
		uid = "email:" + ids.New().String()
	} else if err != nil {
		return "", err
	}
	return o.Minter.CustomTokenWithEmail(ctx, uid, email)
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
