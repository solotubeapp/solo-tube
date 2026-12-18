package httpapi

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"slices"
	"time"

	"github.com/google/uuid"

	"github.com/solotubeapp/solo-tube/backend/internal/iap"
	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// In-App Purchase (wave 3). The app sends each store purchase here and finishes the
// store transaction only after a 200: the server verifies it with the store, links it
// to the caller's account and recomputes Premium. The stores' server notifications
// (renewals, expiry, refunds, grace periods, plan changes) arrive on the webhooks and
// update the same subscription rows, so Premium follows the store even when the app
// is never opened again.

// IAP holds the store clients. A nil field turns that store off (503 iap_unavailable).
type IAP struct {
	Apple    *iap.AppleVerifier // StoreKit 2 transactions + App Store Server Notifications
	AppStore *iap.AppStoreAPI   // optional: current renewal state from Apple
	Play     iap.Play           // Google Play Developer API
	Push     *iap.PushVerifier  // RTDN Pub/Sub push OIDC check (or Cfg.GoogleRTDNToken)
}

func iapUnavailable(w http.ResponseWriter, store string) {
	writeErr(w, http.StatusServiceUnavailable, "iap_unavailable", store+" purchases are not set up on this server yet")
}

func (s *Server) knownProduct(id string) bool { return slices.Contains(s.Cfg.IAPProductIDs, id) }

// writePurchaseResult answers a verified purchase with the caller's entitlement.
func (s *Server) writePurchaseResult(w http.ResponseWriter, r *http.Request, err error) {
	switch {
	case errors.Is(err, store.ErrPurchaseOwned):
		writeErr(w, http.StatusConflict, "purchase_owned",
			"This purchase belongs to another Solo Tube account. Sign in with that account to use it.")
	case errors.Is(err, iap.ErrNotAccepted):
		// A genuine purchase this server's configuration refuses (product ids, sandbox):
		// not the learner's fault, and the app keeps the store transaction to retry.
		s.Log.Error("purchase not accepted: check the IAP configuration", "err", err, "user", caller(r).ID)
		writeErr(w, http.StatusUnprocessableEntity, "purchase_not_accepted",
			"Solo Tube can't confirm this purchase yet. Your purchase is safe and will be confirmed later.")
	case errors.Is(err, iap.ErrInvalid), errors.Is(err, iap.ErrNotFound):
		s.Log.Warn("purchase rejected", "err", err, "user", caller(r).ID)
		writeErr(w, http.StatusBadRequest, "invalid_purchase", "the store could not confirm this purchase")
	case err != nil:
		s.Log.Error("purchase verification failed", "err", err, "user", caller(r).ID)
		writeErr(w, http.StatusBadGateway, "store_unavailable", "could not reach the store, try again")
	default:
		s.getEntitlementFresh(w, r)
	}
}

func parseUserID(v string) *uuid.UUID {
	if id, err := uuid.Parse(v); err == nil && id != uuid.Nil {
		return &id
	}
	return nil
}

func notAccepted(what string) error { return fmt.Errorf("%w: %s", iap.ErrNotAccepted, what) }

// appleState verifies a signed transaction and, when the App Store Server API is
// configured, completes it with the subscription's latest transaction and renewal info.
// Without that answer the state comes from the device's payload alone (DeviceOnly).
func (s *Server) appleState(ctx context.Context, jws string) (iap.AppleTransaction, store.Subscription, error) {
	t, err := s.IAP.Apple.Transaction(jws)
	if err != nil {
		return t, store.Subscription{}, err
	}
	var ri *iap.AppleRenewalInfo
	deviceOnly := true
	if api := s.IAP.AppStore; api != nil {
		st, err := api.SubscriptionStatus(ctx, t.OriginalTransactionID, t.Environment != "Production")
		if err == nil {
			if latest, err := s.IAP.Apple.Transaction(st.SignedTransactionInfo); err == nil && latest.OriginalTransactionID == t.OriginalTransactionID {
				t, deviceOnly = latest, false
			}
			if st.SignedRenewalInfo != "" {
				if info, err := s.IAP.Apple.RenewalInfo(st.SignedRenewalInfo); err == nil {
					ri = &info
				}
			}
		} else {
			// The signed transaction alone is enough to grant its period; notifications
			// bring the rest.
			s.Log.Warn("App Store Server API (using the signed transaction)", "err", err)
		}
	}
	sub := iap.AppleState(t, ri, time.Now())
	sub.DeviceOnly = deviceOnly
	return t, sub, nil
}

// postApplePurchase serves POST /v1/iap/apple {signed_transaction}: a StoreKit 2
// transaction (jwsRepresentation) from a purchase or a restore.
func (s *Server) postApplePurchase(w http.ResponseWriter, r *http.Request) {
	if s.IAP.Apple == nil {
		iapUnavailable(w, "App Store")
		return
	}
	var b struct {
		SignedTransaction string `json:"signed_transaction"`
	}
	if !decode(w, r, 64<<10, &b) {
		return
	}
	t, sub, err := s.appleState(r.Context(), b.SignedTransaction)
	if err == nil && !s.knownProduct(t.ProductID) {
		err = notAccepted("product " + t.ProductID + " is not in IAP_PRODUCT_IDS")
	}
	if err != nil {
		s.writePurchaseResult(w, r, err)
		return
	}
	uid := caller(r).ID
	_, err = s.Store.SaveSubscription(r.Context(), sub, &uid, parseUserID(t.AppAccountToken))
	s.writePurchaseResult(w, r, err)
}

// postGooglePurchase serves POST /v1/iap/google {product_id, purchase_token}.
func (s *Server) postGooglePurchase(w http.ResponseWriter, r *http.Request) {
	if s.IAP.Play == nil {
		iapUnavailable(w, "Google Play")
		return
	}
	var b struct {
		ProductID     string `json:"product_id"`
		PurchaseToken string `json:"purchase_token"`
	}
	if !decode(w, r, 8<<10, &b) {
		return
	}
	if b.PurchaseToken == "" || len(b.PurchaseToken) > 512 {
		writeErr(w, http.StatusBadRequest, "invalid_purchase", "invalid purchase token")
		return
	}
	if !s.knownProduct(b.ProductID) {
		s.writePurchaseResult(w, r, notAccepted("product "+b.ProductID+" is not in IAP_PRODUCT_IDS"))
		return
	}
	ctx := r.Context()
	sp, err := s.IAP.Play.Subscription(ctx, b.PurchaseToken)
	if err != nil {
		s.writePurchaseResult(w, r, err)
		return
	}
	sub := iap.GoogleState(sp, b.PurchaseToken, time.Now())
	if !s.knownProduct(sub.ProductID) {
		s.writePurchaseResult(w, r, notAccepted("product "+sub.ProductID+" is not in IAP_PRODUCT_IDS"))
		return
	}
	uid := caller(r).ID
	_, err = s.Store.SaveSubscription(ctx, sub, &uid, parseUserID(iap.GoogleAccount(sp)))
	if (err == nil || errors.Is(err, store.ErrPurchaseOwned)) && iap.NeedsAcknowledge(sp) {
		// Linked to an account (this one, or the one it was bought for): acknowledge so
		// Play does not refund it. The app only completes purchases linked to it.
		if err := s.IAP.Play.Acknowledge(context.WithoutCancel(ctx), sub.ProductID, b.PurchaseToken); err != nil {
			s.Log.Warn("play acknowledge", "err", err)
		}
	}
	s.writePurchaseResult(w, r, err)
}

// ---------------------------------------------------------------- store notifications

// appleNotification serves POST /webhooks/apple: App Store Server Notifications V2
// ({"signedPayload": JWS}, verified like a transaction). 200 = handled; anything else
// makes Apple retry.
func (s *Server) appleNotification(w http.ResponseWriter, r *http.Request) {
	if s.IAP.Apple == nil {
		iapUnavailable(w, "App Store")
		return
	}
	var b struct {
		SignedPayload string `json:"signedPayload"`
	}
	r.Body = http.MaxBytesReader(w, r.Body, 256<<10)
	if err := decodeLoose(r.Body, &b); err != nil {
		writeErr(w, http.StatusBadRequest, "bad_request", "invalid body")
		return
	}
	n, err := s.IAP.Apple.Notification(b.SignedPayload)
	if err != nil {
		s.Log.Warn("apple notification rejected", "err", err)
		writeErr(w, http.StatusBadRequest, "invalid_notification", "notification could not be verified")
		return
	}
	ctx := context.WithoutCancel(r.Context()) // finish once started (Apple retries are slow)
	if n.Data.SignedTransactionInfo == "" {
		// TEST, or a type about no particular subscription: nothing to store.
		s.Log.Info("apple notification", "type", n.NotificationType, "subtype", n.Subtype)
		w.WriteHeader(http.StatusOK)
		return
	}
	t, err := s.IAP.Apple.Transaction(n.Data.SignedTransactionInfo)
	if err != nil {
		s.Log.Warn("apple notification transaction rejected", "err", err, "type", n.NotificationType)
		w.WriteHeader(http.StatusOK) // retrying cannot fix it
		return
	}
	if !s.knownProduct(t.ProductID) {
		// Another subscription of the app (not Premium): nothing to grant.
		s.Log.Warn("apple notification for a product not in IAP_PRODUCT_IDS", "product", t.ProductID, "type", n.NotificationType)
		w.WriteHeader(http.StatusOK)
		return
	}
	var ri *iap.AppleRenewalInfo
	if n.Data.SignedRenewalInfo != "" {
		if info, err := s.IAP.Apple.RenewalInfo(n.Data.SignedRenewalInfo); err == nil {
			ri = &info
		}
	}
	sub := iap.AppleState(t, ri, time.Now())
	if n.SignedDate > 0 && time.UnixMilli(n.SignedDate).After(sub.SignedAt) {
		sub.SignedAt = time.UnixMilli(n.SignedDate).UTC()
	}
	// Recorded in the same transaction as the state: a crash before the commit leaves
	// neither, and Apple's retry is processed.
	res, fresh, err := s.Store.SaveNotifiedSubscription(ctx, "apple", n.NotificationUUID, n.NotificationType, sub, parseUserID(t.AppAccountToken))
	if err != nil {
		s.internal(w, r, err)
		return
	}
	if fresh {
		s.Log.Info("apple notification", "type", n.NotificationType, "subtype", n.Subtype, "status", res.Sub.Status,
			"env", res.Sub.Environment, "linked", res.UserID != nil, "stale", res.Stale)
	}
	w.WriteHeader(http.StatusOK)
}

// googleNotification serves POST /webhooks/google: Play real-time developer
// notifications through an authenticated Pub/Sub push subscription. The notification
// only names the purchase; its state is read from the Play Developer API.
func (s *Server) googleNotification(w http.ResponseWriter, r *http.Request) {
	if s.IAP.Play == nil {
		iapUnavailable(w, "Google Play")
		return
	}
	switch {
	case s.IAP.Push != nil:
		if err := s.IAP.Push.Verify(r.Context(), bearer(r)); err != nil {
			s.Log.Warn("rtdn push rejected", "err", err)
			writeErr(w, http.StatusUnauthorized, "unauthenticated", "push not authenticated")
			return
		}
	case s.Cfg.GoogleRTDNToken != "":
		if !constantTimeEq(r.URL.Query().Get("token"), s.Cfg.GoogleRTDNToken) {
			writeErr(w, http.StatusUnauthorized, "unauthenticated", "push not authenticated")
			return
		}
	default:
		iapUnavailable(w, "Google Play notifications")
		return
	}
	body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 64<<10))
	if err != nil {
		writeErr(w, http.StatusBadRequest, "bad_request", "invalid body")
		return
	}
	n, msgID, err := iap.DecodeRTDN(body)
	if err != nil || (n.PackageName != "" && n.PackageName != s.Cfg.GooglePlayPackage) {
		// Acknowledge (2xx) so Pub/Sub does not redeliver a message no retry can fix.
		s.Log.Warn("rtdn ignored", "err", err, "package", n.PackageName)
		w.WriteHeader(http.StatusNoContent)
		return
	}
	token, voided := "", false
	switch {
	case n.SubscriptionNotification != nil:
		token = n.SubscriptionNotification.PurchaseToken
	case n.VoidedPurchaseNotification != nil:
		token, voided = n.VoidedPurchaseNotification.PurchaseToken, true
	}
	if token == "" || len(token) > 512 {
		w.WriteHeader(http.StatusNoContent) // test notification or a one-time product
		return
	}
	ctx := context.WithoutCancel(r.Context())
	if seen, err := s.Store.NotificationSeen(ctx, "google", msgID); err != nil {
		s.internal(w, r, err)
		return
	} else if seen {
		w.WriteHeader(http.StatusNoContent) // redelivery of an applied message
		return
	}
	sp, err := s.IAP.Play.Subscription(ctx, token)
	if errors.Is(err, iap.ErrNotFound) || errors.Is(err, iap.ErrInvalid) {
		s.Log.Warn("rtdn purchase unknown to Play", "err", err)
		w.WriteHeader(http.StatusNoContent)
		return
	}
	if err != nil {
		s.Log.Error("rtdn: play api", "err", err)
		writeErr(w, http.StatusBadGateway, "store_unavailable", "play api unavailable")
		return
	}
	now := time.Now()
	sub := iap.GoogleState(sp, token, now)
	if !s.knownProduct(sub.ProductID) {
		s.Log.Warn("rtdn for a product not in IAP_PRODUCT_IDS", "product", sub.ProductID)
		w.WriteHeader(http.StatusNoContent)
		return
	}
	if voided {
		// A voided order is a refund or chargeback of one order: of the current period
		// (revoke), or of an earlier renewal while the subscription goes on. Play's own
		// state already shows a revocation; otherwise only the current order counts.
		v := n.VoidedPurchaseNotification
		end := sub.EntitledUntil()
		if end == nil || !end.After(now) || (v.OrderID != "" && v.OrderID == sub.LatestTxnID) {
			sub.Status, sub.RevokedAt, sub.AutoRenew = store.SubRevoked, &now, false
		} else {
			s.Log.Info("rtdn: voided order is not the current one; keeping Play's state", "order", v.OrderID)
		}
	}
	// Recorded in the same transaction as the state (see SaveNotifiedSubscription): a
	// concurrent redelivery waits for this one, and a failure leaves no record.
	res, fresh, err := s.Store.SaveNotifiedSubscription(ctx, "google", msgID, rtdnKind(n), sub, parseUserID(iap.GoogleAccount(sp)))
	if err != nil {
		s.internal(w, r, err)
		return
	}
	if fresh && iap.NeedsAcknowledge(sp) && sub.Status != store.SubRevoked {
		if err := s.IAP.Play.Acknowledge(ctx, sub.ProductID, token); err != nil {
			s.Log.Warn("play acknowledge", "err", err)
		}
	}
	if fresh {
		s.Log.Info("rtdn", "kind", rtdnKind(n), "status", res.Sub.Status, "linked", res.UserID != nil, "stale", res.Stale)
	}
	w.WriteHeader(http.StatusNoContent)
}

func rtdnKind(n iap.RTDN) string {
	switch {
	case n.SubscriptionNotification != nil:
		return "subscription:" + itoa64(int64(n.SubscriptionNotification.NotificationType))
	case n.VoidedPurchaseNotification != nil:
		return "voided"
	case n.TestNotification != nil:
		return "test"
	}
	return "other"
}

// decodeLoose decodes a JSON body that may carry fields the server does not use
// (store payloads grow over time).
func decodeLoose(body io.Reader, v any) error { return json.NewDecoder(body).Decode(v) }
