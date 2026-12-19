// Package iap verifies App Store and Google Play subscription purchases and store
// server notifications, and maps them to store.Subscription states.
//
// Apple (StoreKit 2): the app sends the transaction's signed JWS. Its x5c chain is
// verified locally up to Apple Root CA - G3 (embedded, fingerprint pinned) and its
// ES256 signature checked, so no network call is needed; with App Store Server API
// credentials the server additionally fetches the subscription's current status
// (renewal info, grace period). Google: the server asks the Play Developer API
// (purchases.subscriptionsv2.get) with a service account, and acknowledges.
package iap

import (
	"bytes"
	"crypto/ecdsa"
	"crypto/sha256"
	"crypto/x509"
	"encoding/asn1"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"math/big"
	"strings"
	"time"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// ErrInvalid means a signed payload or purchase failed verification: a verdict about
// that purchase (forged, another app's, not a subscription, unknown to the store).
// Retrying the same input cannot succeed.
var ErrInvalid = errors.New("iap: invalid purchase")

// ErrNotAccepted means a genuine purchase this server is not configured to accept (a
// product id missing from IAP_PRODUCT_IDS, a sandbox purchase without
// APPLE_ALLOW_SANDBOX). It is about the server, not the purchase: the app keeps the
// store transaction so it can be confirmed once the configuration is fixed.
var ErrNotAccepted = errors.New("iap: purchase not accepted by this server")

// appleRootG3PEM is Apple Root CA - G3 (https://www.apple.com/certificateauthority/),
// the root of every App Store signed transaction, renewal info and notification.
const appleRootG3PEM = `-----BEGIN CERTIFICATE-----
MIICQzCCAcmgAwIBAgIILcX8iNLFS5UwCgYIKoZIzj0EAwMwZzEbMBkGA1UEAwwS
QXBwbGUgUm9vdCBDQSAtIEczMSYwJAYDVQQLDB1BcHBsZSBDZXJ0aWZpY2F0aW9u
IEF1dGhvcml0eTETMBEGA1UECgwKQXBwbGUgSW5jLjELMAkGA1UEBhMCVVMwHhcN
MTQwNDMwMTgxOTA2WhcNMzkwNDMwMTgxOTA2WjBnMRswGQYDVQQDDBJBcHBsZSBS
b290IENBIC0gRzMxJjAkBgNVBAsMHUFwcGxlIENlcnRpZmljYXRpb24gQXV0aG9y
aXR5MRMwEQYDVQQKDApBcHBsZSBJbmMuMQswCQYDVQQGEwJVUzB2MBAGByqGSM49
AgEGBSuBBAAiA2IABJjpLz1AcqTtkyJygRMc3RCV8cWjTnHcFBbZDuWmBSp3ZHtf
TjjTuxxEtX/1H7YyYl3J6YRbTzBPEVoA/VhYDKX1DyxNB0cTddqXl5dvMVztK517
IDvYuVTZXpmkOlEKMaNCMEAwHQYDVR0OBBYEFLuw3qFYM4iapIqZ3r6966/ayySr
MA8GA1UdEwEB/wQFMAMBAf8wDgYDVR0PAQH/BAQDAgEGMAoGCCqGSM49BAMDA2gA
MGUCMQCD6cHEFl4aXTQY2e3v9GwOAEZLuN+yRhHFD/3meoyhpmvOwgPUnPWTxnS4
at+qIxUCMG1mihDK1A3UT82NQz60imOlM27jbdoXt2QfyFMm+YhidDkLF1vLUagM
6BgD56KyKA==
-----END CERTIFICATE-----
`

// appleRootG3SHA256 pins the embedded root (SHA-256 of its DER encoding).
const appleRootG3SHA256 = "63343abfb89a6a03ebb57e9b3f5fa7be7c4f5c756f3017b3a8c488c3653e9179"

// Apple's marker extensions: the leaf (App Store receipt signing) and the
// intermediate (Apple Worldwide Developer Relations) certificates carry them.
var (
	oidAppleLeaf         = asn1.ObjectIdentifier{1, 2, 840, 113635, 100, 6, 11, 1}
	oidAppleIntermediate = asn1.ObjectIdentifier{1, 2, 840, 113635, 100, 6, 2, 1}
)

// AppleRoots returns a pool with Apple Root CA - G3.
func AppleRoots() *x509.CertPool {
	pool := x509.NewCertPool()
	pool.AddCert(pinnedRoot(appleRootG3PEM, appleRootG3SHA256))
	return pool
}

// pinnedRoot parses a PEM certificate whose DER must hash to pin (SHA-256, hex); it
// panics otherwise: the embedded root is part of the binary.
func pinnedRoot(pemText, pin string) *x509.Certificate {
	block, _ := pem.Decode([]byte(pemText))
	if block == nil {
		panic("iap: embedded root certificate is not PEM")
	}
	sum := sha256.Sum256(block.Bytes)
	if hex.EncodeToString(sum[:]) != pin {
		panic("iap: embedded Apple root certificate does not match its pinned fingerprint")
	}
	cert, err := x509.ParseCertificate(block.Bytes)
	if err != nil {
		panic(err)
	}
	return cert
}

// AppleVerifier verifies App Store signed data (JWS with an x5c chain).
type AppleVerifier struct {
	Roots    *x509.CertPool // AppleRoots(); tests use their own
	BundleID string
	// AppAppleID is the app's numeric App Store id; when set, production notifications
	// must name it.
	AppAppleID int64
	// AllowSandbox accepts Sandbox and Xcode transactions. App Review buys in the
	// sandbox against the production server, so production needs it while a build is in
	// review; such subscriptions are stored with environment "sandbox" (shown in the
	// entitlement) and their accelerated renewals end them within hours.
	AllowSandbox bool
	// SkipOIDCheck turns off the Apple marker-extension check (tests with a generated chain).
	SkipOIDCheck bool
	Now          func() time.Time
}

func (v *AppleVerifier) now() time.Time {
	if v.Now != nil {
		return v.Now()
	}
	return time.Now()
}

// VerifyJWS checks the x5c chain and the ES256 signature of a compact JWS and returns
// its decoded payload.
func (v *AppleVerifier) VerifyJWS(jws string) ([]byte, error) {
	parts := strings.Split(jws, ".")
	if len(parts) != 3 || len(jws) > 64<<10 {
		return nil, fmt.Errorf("%w: not a compact JWS", ErrInvalid)
	}
	rawHeader, err := base64.RawURLEncoding.DecodeString(parts[0])
	if err != nil {
		return nil, fmt.Errorf("%w: header encoding", ErrInvalid)
	}
	var h struct {
		Alg string   `json:"alg"`
		X5c []string `json:"x5c"`
	}
	if err := json.Unmarshal(rawHeader, &h); err != nil {
		return nil, fmt.Errorf("%w: header", ErrInvalid)
	}
	if h.Alg != "ES256" || len(h.X5c) < 2 {
		return nil, fmt.Errorf("%w: unexpected alg %q or certificate chain", ErrInvalid, h.Alg)
	}
	certs := make([]*x509.Certificate, len(h.X5c))
	for i, c := range h.X5c {
		der, err := base64.StdEncoding.DecodeString(c)
		if err != nil {
			return nil, fmt.Errorf("%w: certificate %d encoding", ErrInvalid, i)
		}
		if certs[i], err = x509.ParseCertificate(der); err != nil {
			return nil, fmt.Errorf("%w: certificate %d: %v", ErrInvalid, i, err)
		}
	}
	inter := x509.NewCertPool()
	for _, c := range certs[1:] {
		inter.AddCert(c)
	}
	if _, err := certs[0].Verify(x509.VerifyOptions{
		Roots: v.Roots, Intermediates: inter, CurrentTime: v.now(), KeyUsages: []x509.ExtKeyUsage{x509.ExtKeyUsageAny},
	}); err != nil {
		return nil, fmt.Errorf("%w: certificate chain: %v", ErrInvalid, err)
	}
	if !v.SkipOIDCheck && (!hasExt(certs[0], oidAppleLeaf) || !hasExt(certs[1], oidAppleIntermediate)) {
		return nil, fmt.Errorf("%w: not an App Store signing certificate", ErrInvalid)
	}
	pub, ok := certs[0].PublicKey.(*ecdsa.PublicKey)
	if !ok {
		return nil, fmt.Errorf("%w: leaf key is not ECDSA", ErrInvalid)
	}
	sig, err := base64.RawURLEncoding.DecodeString(parts[2])
	if err != nil || len(sig) != 64 {
		return nil, fmt.Errorf("%w: signature encoding", ErrInvalid)
	}
	digest := sha256.Sum256([]byte(parts[0] + "." + parts[1]))
	r, s := new(big.Int).SetBytes(sig[:32]), new(big.Int).SetBytes(sig[32:])
	if !ecdsa.Verify(pub, digest[:], r, s) {
		return nil, fmt.Errorf("%w: bad signature", ErrInvalid)
	}
	payload, err := base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil {
		return nil, fmt.Errorf("%w: payload encoding", ErrInvalid)
	}
	return payload, nil
}

func hasExt(c *x509.Certificate, oid asn1.ObjectIdentifier) bool {
	for _, e := range c.Extensions {
		if e.Id.Equal(oid) {
			return true
		}
	}
	return false
}

// AppleTransaction is JWSTransactionDecodedPayload (times in Unix milliseconds).
type AppleTransaction struct {
	TransactionID         string `json:"transactionId"`
	OriginalTransactionID string `json:"originalTransactionId"`
	BundleID              string `json:"bundleId"`
	ProductID             string `json:"productId"`
	PurchaseDate          int64  `json:"purchaseDate"`
	OriginalPurchaseDate  int64  `json:"originalPurchaseDate"`
	ExpiresDate           int64  `json:"expiresDate"`
	Type                  string `json:"type"`
	InAppOwnershipType    string `json:"inAppOwnershipType"`
	SignedDate            int64  `json:"signedDate"`
	OfferType             int    `json:"offerType"`
	OfferDiscountType     string `json:"offerDiscountType"`
	RevocationDate        int64  `json:"revocationDate"`
	RevocationReason      *int   `json:"revocationReason"`
	IsUpgraded            bool   `json:"isUpgraded"`
	AppAccountToken       string `json:"appAccountToken"`
	Environment           string `json:"environment"`
	TransactionReason     string `json:"transactionReason"`
}

// AppleRenewalInfo is JWSRenewalInfoDecodedPayload.
type AppleRenewalInfo struct {
	OriginalTransactionID  string `json:"originalTransactionId"`
	AutoRenewProductID     string `json:"autoRenewProductId"`
	ProductID              string `json:"productId"`
	AutoRenewStatus        int    `json:"autoRenewStatus"`
	IsInBillingRetryPeriod bool   `json:"isInBillingRetryPeriod"`
	GracePeriodExpiresDate int64  `json:"gracePeriodExpiresDate"`
	ExpirationIntent       int    `json:"expirationIntent"`
	SignedDate             int64  `json:"signedDate"`
	Environment            string `json:"environment"`
}

// AppleNotification is responseBodyV2DecodedPayload.
type AppleNotification struct {
	NotificationType string `json:"notificationType"`
	Subtype          string `json:"subtype"`
	NotificationUUID string `json:"notificationUUID"`
	SignedDate       int64  `json:"signedDate"`
	Data             struct {
		AppAppleID            int64  `json:"appAppleId"`
		BundleID              string `json:"bundleId"`
		Environment           string `json:"environment"`
		SignedTransactionInfo string `json:"signedTransactionInfo"`
		SignedRenewalInfo     string `json:"signedRenewalInfo"`
		Status                int    `json:"status"`
	} `json:"data"`
}

func (v *AppleVerifier) checkEnv(env string) error {
	if env != "Production" && !v.AllowSandbox {
		return fmt.Errorf("%w: %s purchases are not accepted (APPLE_ALLOW_SANDBOX)", ErrNotAccepted, env)
	}
	return nil
}

// Transaction verifies and decodes a signed transaction of this app.
func (v *AppleVerifier) Transaction(jws string) (AppleTransaction, error) {
	var t AppleTransaction
	raw, err := v.VerifyJWS(jws)
	if err != nil {
		return t, err
	}
	if err := json.Unmarshal(raw, &t); err != nil {
		return t, fmt.Errorf("%w: transaction payload", ErrInvalid)
	}
	if t.BundleID != v.BundleID {
		return t, fmt.Errorf("%w: transaction of another app (%q)", ErrInvalid, t.BundleID)
	}
	if t.OriginalTransactionID == "" || t.ProductID == "" {
		return t, fmt.Errorf("%w: transaction without ids", ErrInvalid)
	}
	if t.Type != "Auto-Renewable Subscription" {
		return t, fmt.Errorf("%w: not a subscription (%q)", ErrInvalid, t.Type)
	}
	return t, v.checkEnv(t.Environment)
}

// RenewalInfo verifies and decodes signed renewal info.
func (v *AppleVerifier) RenewalInfo(jws string) (AppleRenewalInfo, error) {
	var ri AppleRenewalInfo
	raw, err := v.VerifyJWS(jws)
	if err != nil {
		return ri, err
	}
	if err := json.Unmarshal(raw, &ri); err != nil {
		return ri, fmt.Errorf("%w: renewal info payload", ErrInvalid)
	}
	return ri, nil
}

// Notification verifies and decodes an App Store Server Notification V2 signedPayload.
func (v *AppleVerifier) Notification(signedPayload string) (AppleNotification, error) {
	var n AppleNotification
	raw, err := v.VerifyJWS(signedPayload)
	if err != nil {
		return n, err
	}
	dec := json.NewDecoder(bytes.NewReader(raw))
	if err := dec.Decode(&n); err != nil {
		return n, fmt.Errorf("%w: notification payload", ErrInvalid)
	}
	if n.NotificationUUID == "" {
		return n, fmt.Errorf("%w: notification without id", ErrInvalid)
	}
	if n.Data.BundleID != "" && n.Data.BundleID != v.BundleID {
		return n, fmt.Errorf("%w: notification for another app (%q)", ErrInvalid, n.Data.BundleID)
	}
	if v.AppAppleID != 0 && n.Data.Environment == "Production" && n.Data.AppAppleID != v.AppAppleID {
		return n, fmt.Errorf("%w: notification for another app id", ErrInvalid)
	}
	return n, nil
}

func msTime(ms int64) *time.Time {
	if ms <= 0 {
		return nil
	}
	t := time.UnixMilli(ms).UTC()
	return &t
}

// AppleState maps a verified transaction (and renewal info, when known) to the
// subscription state at now.
func AppleState(t AppleTransaction, ri *AppleRenewalInfo, now time.Time) store.Subscription {
	s := store.Subscription{
		Platform: "apple", OriginalID: t.OriginalTransactionID, ProductID: t.ProductID,
		ExpiresAt: msTime(t.ExpiresDate), RevokedAt: msTime(t.RevocationDate), LatestTxnID: t.TransactionID,
		IsTrial:     t.OfferDiscountType == "FREE_TRIAL" || (t.OfferType == 1 && t.OfferDiscountType == ""),
		Environment: strings.ToLower(t.Environment),
		// Newer purchases (renewals, upgrades) win; events about the same purchase
		// (refund, renewal-preference change) are ordered by when Apple signed them.
		StateAt: time.UnixMilli(t.PurchaseDate).UTC(),
	}
	signed := t.SignedDate
	if ri != nil && ri.SignedDate > signed {
		signed = ri.SignedDate
	}
	if signed > 0 {
		s.SignedAt = time.UnixMilli(signed).UTC()
	}
	if s.Environment == "" {
		s.Environment = "production"
	}
	expired := s.ExpiresAt == nil || !s.ExpiresAt.After(now)
	switch {
	case s.RevokedAt != nil:
		s.Status = store.SubRevoked
	case !expired:
		s.Status = store.SubActive
	case ri != nil && ri.GracePeriodExpiresDate > 0 && msTime(ri.GracePeriodExpiresDate).After(now):
		s.Status, s.GraceUntil = store.SubGrace, msTime(ri.GracePeriodExpiresDate)
	case ri != nil && ri.IsInBillingRetryPeriod:
		s.Status = store.SubBillingRetry
	default:
		s.Status = store.SubExpired
	}
	if ri != nil {
		s.AutoRenew = ri.AutoRenewStatus == 1
	} else {
		s.AutoRenew = s.Status == store.SubActive // unknown until renewal info arrives
	}
	if s.Status == store.SubRevoked || s.Status == store.SubExpired {
		s.AutoRenew = false
	}
	return s
}
