package httpapi

import (
	"context"
	"errors"
	"net/http"
	"strconv"
	"sync"
	"time"

	"github.com/go-chi/chi/v5"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// Premium entitlement, devices and detailed stats (wave 3).
//
// Premium applies to a request when the account has an active Premium period AND the
// request comes from one of the account's Premium devices (X-Device-Id, at most
// store.MaxPremiumDevices). Every Premium check in the API goes through s.access, so a
// device removed from another device is Free from its very next request.

// accessMemo resolves the caller's access once per request (several handlers ask).
type accessMemo struct {
	once sync.Once
	a    store.Access
	err  error
}

const ctxAccess ctxKey = 100

// access returns what the caller's account and device may use right now.
func (s *Server) access(r *http.Request) (store.Access, error) {
	c := caller(r)
	m, _ := r.Context().Value(ctxAccess).(*accessMemo)
	if m == nil {
		return s.Store.DeviceAccess(r.Context(), c.ID, c.DeviceID, time.Now())
	}
	m.once.Do(func() { m.a, m.err = s.Store.DeviceAccess(r.Context(), c.ID, c.DeviceID, time.Now()) })
	return m.a, m.err
}

// premium reports whether Premium applies to this request.
func (s *Server) premium(r *http.Request) (bool, error) {
	a, err := s.access(r)
	return a.Premium, err
}

func withAccessMemo(ctx context.Context) context.Context {
	return context.WithValue(ctx, ctxAccess, &accessMemo{})
}

type subscriptionOut struct {
	Platform  string     `json:"platform"`
	ProductID string     `json:"product_id"`
	Status    string     `json:"status"`
	ExpiresAt *time.Time `json:"expires_at"`
	AutoRenew bool       `json:"auto_renew"`
	IsTrial   bool       `json:"is_trial"`
	// Sandbox: an App Store sandbox / TestFlight or Play test purchase (App Review,
	// testers), not a paid one.
	Sandbox bool `json:"sandbox,omitempty"`
}

// entitlement is the app's view of the caller's plan (GET /v1/me/entitlement and the
// "entitlement" field of GET /v1/me).
type entitlement struct {
	Premium        bool             `json:"premium"`         // Premium applies on this device
	AccountPremium bool             `json:"account_premium"` // the account has Premium (maybe not here)
	PremiumUntil   *time.Time       `json:"premium_until"`
	Device         string           `json:"device"` // ok | limit | removed | none | free
	Subscription   *subscriptionOut `json:"subscription"`
	// Free plan limits the server enforces (the app mirrors them).
	TranslationsPerDay int `json:"translations_per_day"`
	BonusTranslations  int `json:"bonus_translations"`
	MaxDevices         int `json:"max_devices"`
}

func (s *Server) entitlementOf(r *http.Request) (entitlement, error) {
	a, err := s.access(r)
	if err != nil {
		return entitlement{}, err
	}
	e := entitlement{Premium: a.Premium, AccountPremium: a.AccountPremium, PremiumUntil: a.PremiumUntil, Device: a.Device,
		TranslationsPerDay: TranslationsFreePerDay, MaxDevices: store.MaxPremiumDevices}
	uid := caller(r).ID
	if e.BonusTranslations, err = s.Store.BonusTranslations(r.Context(), uid); err != nil {
		return e, err
	}
	if a.PremiumUntil != nil {
		sub, err := s.Store.CurrentSubscription(r.Context(), uid)
		switch {
		case err == nil:
			e.Subscription = &subscriptionOut{Platform: sub.Platform, ProductID: sub.ProductID, Status: sub.Status,
				ExpiresAt: sub.EntitledUntil(), AutoRenew: sub.AutoRenew, IsTrial: sub.IsTrial, Sandbox: sub.Environment == "sandbox"}
		case !errors.Is(err, store.ErrNotFound):
			return e, err
		}
	}
	return e, nil
}

func (s *Server) getEntitlement(w http.ResponseWriter, r *http.Request) {
	e, err := s.entitlementOf(r)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	w.Header().Set("Cache-Control", "private, no-store")
	writeJSON(w, http.StatusOK, e)
}

// ---------------------------------------------------------------- devices

type deviceOut struct {
	store.Device
	ThisDevice bool `json:"this_device"`
}

type devicesOut struct {
	Devices      []deviceOut `json:"devices"`
	Max          int         `json:"max"`
	RemovalsLeft int         `json:"removals_left"`
	Device       string      `json:"device"` // this device's state (entitlement.device)
}

func (s *Server) devicesOf(r *http.Request) (devicesOut, error) {
	c := caller(r)
	a, err := s.access(r)
	if err != nil {
		return devicesOut{}, err
	}
	list, err := s.Store.PremiumDevices(r.Context(), c.ID)
	if err != nil {
		return devicesOut{}, err
	}
	left, err := s.Store.DeviceRemovalsLeft(r.Context(), c.ID, time.Now())
	if err != nil {
		return devicesOut{}, err
	}
	out := devicesOut{Devices: make([]deviceOut, len(list)), Max: store.MaxPremiumDevices, RemovalsLeft: left, Device: a.Device}
	this := ""
	if c.DeviceID != "" {
		this = store.DeviceHandle(c.ID, c.DeviceID)
	}
	for i, d := range list {
		out.Devices[i] = deviceOut{Device: d, ThisDevice: d.ID == this}
	}
	return out, nil
}

// getDevices serves GET /v1/me/devices: the account's Premium devices.
func (s *Server) getDevices(w http.ResponseWriter, r *http.Request) {
	out, err := s.devicesOf(r)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	w.Header().Set("Cache-Control", "private, no-store")
	writeJSON(w, http.StatusOK, out)
}

// claimDevice serves POST /v1/me/devices/claim: use Premium on this device again
// (after it was removed) when a slot is free.
func (s *Server) claimDevice(w http.ResponseWriter, r *http.Request) {
	c := caller(r)
	a, err := s.access(r)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	switch {
	case !a.AccountPremium:
		writeErr(w, http.StatusForbidden, "premium_required", "this account has no Premium")
		return
	case c.DeviceID == "":
		writeErr(w, http.StatusBadRequest, "no_device", "X-Device-Id is required")
		return
	}
	if err := s.Store.ClaimDevice(r.Context(), c.ID, c.DeviceID); err != nil {
		if errors.Is(err, store.ErrDeviceLimit) {
			s.writeDeviceLimit(w, r)
			return
		}
		s.internal(w, r, err)
		return
	}
	s.getEntitlementFresh(w, r)
}

// removeDevice serves DELETE /v1/me/devices/{id}[?claim=1]: sign a device out of
// Premium; with claim=1 this device takes the freed slot (the DeviceLimit screen). The
// id is the device's handle from GET /v1/me/devices (store.DeviceHandle).
func (s *Server) removeDevice(w http.ResponseWriter, r *http.Request) {
	c := caller(r)
	id := chi.URLParam(r, "id")
	if id == "" || len(id) > 64 {
		writeErr(w, http.StatusBadRequest, "bad_device", "invalid device id")
		return
	}
	if c.DeviceID != "" && id == store.DeviceHandle(c.ID, c.DeviceID) {
		writeErr(w, http.StatusBadRequest, "this_device", "this device can't remove itself")
		return
	}
	claim := ""
	if r.URL.Query().Get("claim") == "1" {
		if c.DeviceID == "" {
			writeErr(w, http.StatusBadRequest, "no_device", "X-Device-Id is required")
			return
		}
		claim = c.DeviceID
	}
	err := s.Store.RemoveDevice(r.Context(), c.ID, id, claim, time.Now())
	switch {
	case errors.Is(err, store.ErrRemovalLimit):
		writeErr(w, http.StatusConflict, "removal_limit", "you can remove 3 devices every 30 days")
		return
	case errors.Is(err, store.ErrNotFound):
		writeErr(w, http.StatusNotFound, "not_found", "that device is not using Premium")
		return
	case errors.Is(err, store.ErrDeviceLimit):
		s.writeDeviceLimit(w, r)
		return
	case err != nil:
		s.internal(w, r, err)
		return
	}
	out, err := s.devicesOf(r.WithContext(withAccessMemo(r.Context())))
	if err != nil {
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, out)
}

func (s *Server) writeDeviceLimit(w http.ResponseWriter, r *http.Request) {
	out, err := s.devicesOf(r.WithContext(withAccessMemo(r.Context())))
	if err != nil {
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusConflict, map[string]any{
		"error":   map[string]string{"code": "device_limit", "message": "Premium is already on 3 devices"},
		"devices": out,
	})
}

// getEntitlementFresh answers with the entitlement re-read after a change.
func (s *Server) getEntitlementFresh(w http.ResponseWriter, r *http.Request) {
	s.getEntitlement(w, r.WithContext(withAccessMemo(r.Context())))
}

// ---------------------------------------------------------------- detailed stats

// maxStatsDays bounds GET /v1/me/stats (the app asks for 30).
const maxStatsDays = 92

// getStats serves GET /v1/me/stats?days=30&tz_offset=<minutes>: Premium detailed
// progress (minutes per day, reviews and accuracy, words saved and learned).
func (s *Server) getStats(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	days := 30
	if raw := q.Get("days"); raw != "" {
		n, err := strconv.Atoi(raw)
		if err != nil || n < 1 || n > maxStatsDays {
			writeErr(w, http.StatusBadRequest, "bad_days", "days must be 1 to 92")
			return
		}
		days = n
	}
	today, ok := learnerToday(w, q.Get("tz_offset"), time.Now())
	if !ok {
		return
	}
	premium, err := s.premium(r)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	if !premium {
		writeErr(w, http.StatusForbidden, "premium_required", "detailed stats are part of Premium")
		return
	}
	off, _ := strconv.Atoi(q.Get("tz_offset"))
	st, err := s.Store.Stats(r.Context(), caller(r).ID, today.AddDate(0, 0, 1-days), today, off)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	w.Header().Set("Cache-Control", "private, no-store")
	writeJSON(w, http.StatusOK, st)
}
