package notify

import (
	"context"
	"fmt"
	"log/slog"

	firebase "firebase.google.com/go/v4"
	"firebase.google.com/go/v4/messaging"
	"google.golang.org/api/option"
)

// Message is a push notification.
type Message struct {
	Title, Body string
	ImageURL    string
	// CollapseKey makes a newer push replace an older one with the same key on the
	// device (one entry per channel in the notification centre).
	CollapseKey string
	// Data reaches the app; "route" is where a tap opens (go_router location).
	Data map[string]string
}

// Result is the outcome for one device token.
type Result struct {
	Token string
	Err   error
	// Invalid: the token will never work again (app uninstalled, token rotated); it is
	// removed from the database.
	Invalid bool
}

// Sender delivers a message to device tokens. FCM in production, a fake in tests.
type Sender interface {
	Send(ctx context.Context, tokens []string, m Message) ([]Result, error)
}

// FCM sends through Firebase Cloud Messaging (Android directly, iOS through APNs; the
// APNs auth key is uploaded to the Firebase project, not configured here).
type FCM struct {
	client *messaging.Client
}

// NewFCM builds the sender with Application Default Credentials (service account).
// opts are extra client options (tests point the endpoint at a fake server).
func NewFCM(ctx context.Context, projectID string, opts ...option.ClientOption) (*FCM, error) {
	// NewApp only fails when it has to read the config file, i.e. for a nil config.
	app, _ := firebase.NewApp(ctx, &firebase.Config{ProjectID: projectID}, opts...)
	c, err := app.Messaging(ctx)
	if err != nil {
		return nil, fmt.Errorf("firebase messaging: %w", err)
	}
	return &FCM{client: c}, nil
}

// Send implements Sender (FCM allows 500 tokens per multicast; a user has a handful).
func (f *FCM) Send(ctx context.Context, tokens []string, m Message) ([]Result, error) {
	var out []Result
	for start := 0; start < len(tokens); start += 500 {
		batch := tokens[start:min(start+500, len(tokens))]
		resp, err := f.client.SendEachForMulticast(ctx, fcmMessage(batch, m))
		if err != nil {
			return out, err
		}
		for i, r := range resp.Responses {
			res := Result{Token: batch[i]}
			if !r.Success {
				res.Err = r.Error
				res.Invalid = messaging.IsUnregistered(r.Error) || messaging.IsSenderIDMismatch(r.Error) ||
					messaging.IsRegistrationTokenNotRegistered(r.Error)
			}
			out = append(out, res)
		}
	}
	return out, nil
}

func fcmMessage(tokens []string, m Message) *messaging.MulticastMessage {
	return &messaging.MulticastMessage{
		Tokens:       tokens,
		Data:         m.Data,
		Notification: &messaging.Notification{Title: m.Title, Body: m.Body, ImageURL: m.ImageURL},
		Android: &messaging.AndroidConfig{
			CollapseKey: m.CollapseKey,
			Priority:    "normal",
			// The app creates the "new_videos" channel (MainActivity); a tap opens the
			// launcher activity and firebase_messaging hands the data to the app.
			Notification: &messaging.AndroidNotification{ChannelID: "new_videos", Tag: m.CollapseKey},
		},
		APNS: &messaging.APNSConfig{
			Headers: map[string]string{"apns-collapse-id": m.CollapseKey, "apns-priority": "5"},
			Payload: &messaging.APNSPayload{Aps: &messaging.Aps{ThreadID: m.CollapseKey, MutableContent: m.ImageURL != ""}},
		},
	}
}

// LogSender only logs (development without Firebase credentials).
type LogSender struct{ Log *slog.Logger }

// Send implements Sender.
func (l LogSender) Send(_ context.Context, tokens []string, m Message) ([]Result, error) {
	l.Log.Info("push (log only)", "devices", len(tokens), "title", m.Title, "body", m.Body, "route", m.Data["route"])
	out := make([]Result, len(tokens))
	for i, t := range tokens {
		out[i] = Result{Token: t}
	}
	return out, nil
}
