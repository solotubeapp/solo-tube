package iap

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"time"

	"google.golang.org/api/androidpublisher/v3"
	"google.golang.org/api/googleapi"
	"google.golang.org/api/option"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// Play is the part of the Google Play Developer API the server uses.
type Play interface {
	// Subscription returns the current state of a subscription purchase token.
	Subscription(ctx context.Context, token string) (*androidpublisher.SubscriptionPurchaseV2, error)
	// Acknowledge acknowledges a subscription purchase (Play refunds unacknowledged
	// purchases after three days).
	Acknowledge(ctx context.Context, productID, token string) error
}

// PlayAPI implements Play with the official client and a service account that has
// the "View financial data" and "Manage orders and subscriptions" permissions.
type PlayAPI struct {
	PackageName string
	svc         *androidpublisher.Service
}

// NewPlayAPI builds the client. opts carry the credentials (option.WithAuthCredentialsFile)
// or, in tests, an endpoint.
func NewPlayAPI(ctx context.Context, packageName string, opts ...option.ClientOption) (*PlayAPI, error) {
	svc, err := androidpublisher.NewService(ctx, opts...)
	if err != nil {
		return nil, fmt.Errorf("iap: play api: %w", err)
	}
	return &PlayAPI{PackageName: packageName, svc: svc}, nil
}

func playErr(err error) error {
	var ge *googleapi.Error
	if errors.As(err, &ge) {
		switch ge.Code {
		case http.StatusNotFound, http.StatusGone:
			return ErrNotFound
		case http.StatusBadRequest:
			return fmt.Errorf("%w: %s", ErrInvalid, ge.Message)
		}
	}
	return err
}

// Subscription implements Play.
func (p *PlayAPI) Subscription(ctx context.Context, token string) (*androidpublisher.SubscriptionPurchaseV2, error) {
	sp, err := p.svc.Purchases.Subscriptionsv2.Get(p.PackageName, token).Context(ctx).Do()
	return sp, playErr(err)
}

// Acknowledge implements Play.
func (p *PlayAPI) Acknowledge(ctx context.Context, productID, token string) error {
	err := p.svc.Purchases.Subscriptions.Acknowledge(p.PackageName, productID, token, &androidpublisher.SubscriptionPurchasesAcknowledgeRequest{}).Context(ctx).Do()
	return playErr(err)
}

// NeedsAcknowledge reports a purchase that is paid (or in its trial) but not acknowledged.
func NeedsAcknowledge(sp *androidpublisher.SubscriptionPurchaseV2) bool {
	return sp.AcknowledgementState == "ACKNOWLEDGEMENT_STATE_PENDING" &&
		(sp.SubscriptionState == "SUBSCRIPTION_STATE_ACTIVE" || sp.SubscriptionState == "SUBSCRIPTION_STATE_IN_GRACE_PERIOD")
}

// GoogleAccount is the account the purchase was made for (BillingFlowParams
// obfuscatedAccountId, which the app sets to the user id), or "".
func GoogleAccount(sp *androidpublisher.SubscriptionPurchaseV2) string {
	if sp.ExternalAccountIdentifiers != nil {
		return sp.ExternalAccountIdentifiers.ObfuscatedExternalAccountId
	}
	return ""
}

// GoogleProduct is the purchase's product (its first line item; one per subscription here).
func GoogleProduct(sp *androidpublisher.SubscriptionPurchaseV2) string {
	if len(sp.LineItems) > 0 {
		return sp.LineItems[0].ProductId
	}
	return ""
}

// GoogleState maps a Play subscription purchase to its state at now.
func GoogleState(sp *androidpublisher.SubscriptionPurchaseV2, token string, now time.Time) store.Subscription {
	s := store.Subscription{Platform: "google", OriginalID: token, LinkedID: sp.LinkedPurchaseToken,
		Environment: "production", StateAt: now.UTC()}
	if sp.TestPurchase != nil {
		s.Environment = "sandbox"
	}
	// The line item that ends last carries the access (one product per purchase here).
	for _, li := range sp.LineItems {
		t, err := time.Parse(time.RFC3339Nano, li.ExpiryTime)
		if err != nil {
			continue
		}
		if s.ExpiresAt == nil || t.After(*s.ExpiresAt) {
			t = t.UTC()
			s.ExpiresAt, s.ProductID = &t, li.ProductId
			s.AutoRenew = li.AutoRenewingPlan != nil && li.AutoRenewingPlan.AutoRenewEnabled
			s.IsTrial = li.OfferPhase != nil && li.OfferPhase.FreeTrial != nil
			if li.LatestSuccessfulOrderId != "" {
				s.LatestTxnID = li.LatestSuccessfulOrderId
			}
		}
	}
	if s.ProductID == "" {
		s.ProductID = GoogleProduct(sp)
	}
	expired := s.ExpiresAt == nil || !s.ExpiresAt.After(now)
	switch sp.SubscriptionState {
	case "SUBSCRIPTION_STATE_ACTIVE", "SUBSCRIPTION_STATE_CANCELED":
		s.Status = store.SubActive
		if expired {
			s.Status = store.SubExpired
		}
	case "SUBSCRIPTION_STATE_IN_GRACE_PERIOD":
		// Play moves expiryTime to the end of the grace period; until the next RTDN
		// (recovered / on hold) a passed expiry keeps a day of access.
		s.Status = store.SubGrace
		g := now.Add(24 * time.Hour).UTC()
		if !expired {
			g = *s.ExpiresAt
		}
		s.GraceUntil = &g
	case "SUBSCRIPTION_STATE_ON_HOLD":
		s.Status = store.SubOnHold
	case "SUBSCRIPTION_STATE_PAUSED":
		s.Status = store.SubPaused
	case "SUBSCRIPTION_STATE_PENDING", "SUBSCRIPTION_STATE_PENDING_PURCHASE_CANCELED":
		s.Status = store.SubPending
	default:
		s.Status = store.SubExpired
	}
	if s.Status != store.SubActive && s.Status != store.SubGrace {
		s.AutoRenew = false
	}
	return s
}

// RTDN is a Google Play real-time developer notification (the Pub/Sub message data).
type RTDN struct {
	Version                  string `json:"version"`
	PackageName              string `json:"packageName"`
	EventTimeMillis          string `json:"eventTimeMillis"`
	SubscriptionNotification *struct {
		NotificationType int    `json:"notificationType"`
		PurchaseToken    string `json:"purchaseToken"`
		SubscriptionID   string `json:"subscriptionId"`
	} `json:"subscriptionNotification"`
	VoidedPurchaseNotification *struct {
		PurchaseToken string `json:"purchaseToken"`
		OrderID       string `json:"orderId"`
		ProductType   int    `json:"productType"`
		RefundType    int    `json:"refundType"`
	} `json:"voidedPurchaseNotification"`
	TestNotification *struct {
		Version string `json:"version"`
	} `json:"testNotification"`
}

// PubSubPush is the body Pub/Sub posts to a push endpoint.
type PubSubPush struct {
	Message struct {
		Data      string `json:"data"`
		MessageID string `json:"messageId"`
	} `json:"message"`
	Subscription string `json:"subscription"`
}

// DecodeRTDN parses a Pub/Sub push body into the notification and its message id.
func DecodeRTDN(body []byte) (RTDN, string, error) {
	var p PubSubPush
	var n RTDN
	if err := json.Unmarshal(body, &p); err != nil || p.Message.MessageID == "" {
		return n, "", fmt.Errorf("%w: not a Pub/Sub push", ErrInvalid)
	}
	data, err := base64.StdEncoding.DecodeString(p.Message.Data)
	if err != nil {
		return n, "", fmt.Errorf("%w: message data encoding", ErrInvalid)
	}
	if err := json.Unmarshal(data, &n); err != nil {
		return n, "", fmt.Errorf("%w: notification", ErrInvalid)
	}
	return n, p.Message.MessageID, nil
}
