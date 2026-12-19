// Package iaptest makes fake App Store signing chains and Google OIDC tokens for
// tests: a generated root CA stands in for Apple Root CA - G3, and JWS payloads are
// signed the way the App Store signs them (ES256, x5c = leaf, intermediate, root).
package iaptest

import (
	"crypto"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/rsa"
	"crypto/sha256"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/asn1"
	"encoding/base64"
	"encoding/json"
	"math/big"
	"net/http"
	"net/http/httptest"
	"time"
)

// AppleChain is a root CA, an intermediate and a leaf that signs JWS like the App Store.
type AppleChain struct {
	Roots *x509.CertPool
	leaf  *ecdsa.PrivateKey
	x5c   []string
}

var (
	oidLeaf         = asn1.ObjectIdentifier{1, 2, 840, 113635, 100, 6, 11, 1}
	oidIntermediate = asn1.ObjectIdentifier{1, 2, 840, 113635, 100, 6, 2, 1}
)

// NewAppleChain generates a chain valid from an hour ago for a year. markers adds
// Apple's certificate marker extensions (the verifier checks them).
func NewAppleChain(markers bool) *AppleChain {
	now := time.Now()
	mk := func(cn string, ca bool, ext asn1.ObjectIdentifier, parent *x509.Certificate, parentKey *ecdsa.PrivateKey) (*x509.Certificate, *ecdsa.PrivateKey) {
		key, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
		serial, _ := rand.Int(rand.Reader, big.NewInt(1<<62))
		tpl := &x509.Certificate{
			SerialNumber: serial, Subject: pkix.Name{CommonName: cn},
			NotBefore: now.Add(-time.Hour), NotAfter: now.AddDate(1, 0, 0),
			IsCA: ca, BasicConstraintsValid: true,
			KeyUsage: x509.KeyUsageDigitalSignature | x509.KeyUsageCertSign,
		}
		if markers && ext != nil {
			tpl.ExtraExtensions = []pkix.Extension{{Id: ext, Value: []byte{0x05, 0x00}}}
		}
		if parent == nil {
			parent, parentKey = tpl, key
		}
		c, _ := x509.ParseCertificate(must(x509.CreateCertificate(rand.Reader, tpl, parent, &key.PublicKey, parentKey)))
		return c, key
	}
	root, rootKey := mk("Test Root CA - G3", true, nil, nil, nil)
	inter, interKey := mk("Test WWDR", true, oidIntermediate, root, rootKey)
	leaf, leafKey := mk("Test StoreKit signing", false, oidLeaf, inter, interKey)
	pool := x509.NewCertPool()
	pool.AddCert(root)
	enc := base64.StdEncoding.EncodeToString
	return &AppleChain{Roots: pool, leaf: leafKey, x5c: []string{enc(leaf.Raw), enc(inter.Raw), enc(root.Raw)}}
}

// must panics on a failure of a fixture that cannot fail with valid inputs.
func must[T any](v T, err error) T {
	if err != nil {
		panic(err)
	}
	return v
}

// X5c is the chain as the JWS header carries it (leaf, intermediate, root).
func (c *AppleChain) X5c() []string { return c.x5c }

// Sign returns a compact JWS of payload (marshalled to JSON).
func (c *AppleChain) Sign(payload any) string {
	p, _ := json.Marshal(payload)
	return c.SignSegment(base64.RawURLEncoding.EncodeToString(p))
}

// SignSegment returns a compact JWS whose payload segment is seg, as given (so a test
// can sign a payload that is not valid base64url).
func (c *AppleChain) SignSegment(seg string) string {
	h, _ := json.Marshal(map[string]any{"alg": "ES256", "x5c": c.x5c})
	signing := base64.RawURLEncoding.EncodeToString(h) + "." + seg
	d := sha256.Sum256([]byte(signing))
	rs := must(ecdsaSign(c.leaf, d[:]))
	r, s := rs[0], rs[1]
	sig := make([]byte, 64)
	r.FillBytes(sig[:32])
	s.FillBytes(sig[32:])
	return signing + "." + base64.RawURLEncoding.EncodeToString(sig)
}

func ecdsaSign(k *ecdsa.PrivateKey, digest []byte) ([2]*big.Int, error) {
	r, s, err := ecdsa.Sign(rand.Reader, k, digest)
	return [2]*big.Int{r, s}, err
}

// Ms is t in Unix milliseconds (App Store payload times).
func Ms(t time.Time) int64 { return t.UnixMilli() }

// Transaction is a signed-transaction payload with sensible defaults.
func Transaction(bundle, original, txn, product string, purchased, expires time.Time) map[string]any {
	return map[string]any{
		"transactionId": txn, "originalTransactionId": original, "bundleId": bundle, "productId": product,
		"purchaseDate": Ms(purchased), "originalPurchaseDate": Ms(purchased), "expiresDate": Ms(expires),
		"type": "Auto-Renewable Subscription", "inAppOwnershipType": "PURCHASED", "signedDate": Ms(time.Now()),
		"environment": "Production", "transactionReason": "PURCHASE",
	}
}

// Google signs OIDC tokens like Google does for Pub/Sub push and serves its key set.
type Google struct {
	Key     *rsa.PrivateKey
	KID     string
	Certs   *httptest.Server
	Fetches int
}

// NewGoogle starts a key-set server (close it with Close).
func NewGoogle() *Google {
	key, _ := rsa.GenerateKey(rand.Reader, 2048)
	g := &Google{Key: key, KID: "test-kid"}
	g.Certs = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		g.Fetches++
		e := big.NewInt(int64(key.E)).Bytes()
		_ = json.NewEncoder(w).Encode(map[string]any{"keys": []map[string]string{{
			"kid": g.KID, "kty": "RSA", "alg": "RS256", "use": "sig",
			"n": base64.RawURLEncoding.EncodeToString(key.N.Bytes()), "e": base64.RawURLEncoding.EncodeToString(e),
		}}})
	}))
	return g
}

// Close stops the key-set server.
func (g *Google) Close() { g.Certs.Close() }

// Token signs claims (RS256).
func (g *Google) Token(claims map[string]any) string {
	h, _ := json.Marshal(map[string]string{"alg": "RS256", "kid": g.KID, "typ": "JWT"})
	c, _ := json.Marshal(claims)
	signing := base64.RawURLEncoding.EncodeToString(h) + "." + base64.RawURLEncoding.EncodeToString(c)
	d := sha256.Sum256([]byte(signing))
	sig := must(rsa.SignPKCS1v15(rand.Reader, g.Key, crypto.SHA256, d[:]))
	return signing + "." + base64.RawURLEncoding.EncodeToString(sig)
}

// PushClaims are valid Pub/Sub push claims for audience and email.
func PushClaims(audience, email string) map[string]any {
	now := time.Now()
	return map[string]any{"iss": "https://accounts.google.com", "aud": audience, "email": email, "email_verified": true,
		"iat": now.Unix(), "exp": now.Add(time.Hour).Unix(), "sub": "1234"}
}
