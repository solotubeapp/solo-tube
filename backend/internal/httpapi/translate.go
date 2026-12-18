package httpapi

import (
	"context"
	"net/http"
	"strconv"
	"time"

	"github.com/google/uuid"
	"github.com/redis/go-redis/v9"

	"github.com/solotubeapp/solo-tube/backend/internal/store"
)

// Free tap-translations (wave 3): TranslationsFreePerDay different words per
// learner-local day, then the account's bonus translations (referral rewards, spent
// one per word). Premium is unlimited. A word already translated today is free again.
//
// The day's words live in a Redis set per learner and day (no database write per
// tap); the learner's UTC offset is pinned for translateTZPin so changing the phone's
// time zone does not open a new day. If Redis is down the lookup is allowed.

// TranslationsFreePerDay is the Free plan's daily number of word translations.
const TranslationsFreePerDay = 20

// defaultTZOffset is used when the app sends no tz_offset (Vietnam, UTC+7).
const defaultTZOffset = 7 * 60

const translateTZPin = 20 * time.Hour

// translateTake adds the word to the day's set when it is already in it or the set
// has room. Returns {allowed (0/1), words in the set}.
var translateTake = redis.NewScript(`
if redis.call('SISMEMBER', KEYS[1], ARGV[1]) == 1 then
  return {1, redis.call('SCARD', KEYS[1])}
end
local n = redis.call('SCARD', KEYS[1])
if n < tonumber(ARGV[2]) or ARGV[4] == '1' then
  redis.call('SADD', KEYS[1], ARGV[1])
  redis.call('EXPIRE', KEYS[1], ARGV[3])
  return {1, n + 1}
end
return {0, n}
`)

// translationQuota is the learner's translations today.
type translationQuota struct {
	Day     string `json:"day"`
	Used    int    `json:"used"`  // different words translated today
	Limit   int    `json:"limit"` // daily Free words (0 = unlimited, Premium)
	Bonus   int    `json:"bonus"` // bonus translations left
	Premium bool   `json:"premium"`
}

// translateDay is the learner's local day: the pinned offset, or deviceOffset (which
// becomes the pin).
func (s *Server) translateDay(ctx context.Context, user uuid.UUID, deviceOffset int, now time.Time) time.Time {
	key := "tr:tz:" + user.String()
	off := deviceOffset
	if ok, err := s.Redis.SetNX(ctx, key, deviceOffset, translateTZPin).Result(); err == nil && !ok {
		if v, err := s.Redis.Get(ctx, key).Int(); err == nil {
			off = v
		}
	}
	return store.LocalDate(now, off)
}

func translateKey(user uuid.UUID, day time.Time) string {
	return "tr:" + user.String() + ":" + day.Format(time.DateOnly)
}

func translateOffset(w http.ResponseWriter, raw string) (int, bool) {
	if raw == "" {
		return defaultTZOffset, true
	}
	return dictationOffset(w, raw)
}

// spendTranslation counts a tap-translation of word. ok=false: the Free translations
// and the bonus are used up (nothing was counted).
func (s *Server) spendTranslation(r *http.Request, word string, offset int) (q translationQuota, ok bool, err error) {
	premium, err := s.premium(r)
	if err != nil {
		return q, false, err
	}
	if premium {
		return translationQuota{Premium: true}, true, nil
	}
	ctx, uid, now := r.Context(), caller(r).ID, time.Now()
	day := s.translateDay(ctx, uid, offset, now)
	q = translationQuota{Day: day.Format(time.DateOnly), Limit: TranslationsFreePerDay}
	key, ttl := translateKey(uid, day), strconv.Itoa(int((48 * time.Hour).Seconds()))
	res, rerr := translateTake.Run(ctx, s.Redis, []string{key}, word, TranslationsFreePerDay, ttl, "0").Int64Slice()
	if rerr != nil || len(res) != 2 {
		s.Log.Warn("translation quota unavailable (allowing)", "err", rerr)
		return q, true, nil
	}
	q.Used = int(res[1])
	if res[0] == 1 {
		q.Bonus, err = s.Store.BonusTranslations(ctx, uid)
		return q, true, err
	}
	// Daily words used up: a bonus translation pays for this word, which then joins
	// today's set (tapping it again today is free).
	spent, err := s.Store.SpendBonusTranslation(ctx, uid)
	if err != nil || !spent {
		return q, false, err
	}
	if res, rerr = translateTake.Run(ctx, s.Redis, []string{key}, word, TranslationsFreePerDay, ttl, "1").Int64Slice(); rerr == nil && len(res) == 2 {
		q.Used = int(res[1])
	}
	q.Bonus, err = s.Store.BonusTranslations(ctx, uid)
	return q, true, err
}

// getTranslationQuota serves GET /v1/translations/quota?tz_offset=<minutes>.
func (s *Server) getTranslationQuota(w http.ResponseWriter, r *http.Request) {
	off, ok := translateOffset(w, r.URL.Query().Get("tz_offset"))
	if !ok {
		return
	}
	premium, err := s.premium(r)
	if err != nil {
		s.internal(w, r, err)
		return
	}
	w.Header().Set("Cache-Control", "private, no-store")
	if premium {
		writeJSON(w, http.StatusOK, translationQuota{Premium: true})
		return
	}
	ctx, uid := r.Context(), caller(r).ID
	day := s.translateDay(ctx, uid, off, time.Now())
	q := translationQuota{Day: day.Format(time.DateOnly), Limit: TranslationsFreePerDay}
	if n, err := s.Redis.SCard(ctx, translateKey(uid, day)).Result(); err == nil {
		q.Used = int(n)
	}
	if q.Bonus, err = s.Store.BonusTranslations(ctx, uid); err != nil {
		s.internal(w, r, err)
		return
	}
	writeJSON(w, http.StatusOK, q)
}

func setTranslationHeaders(w http.ResponseWriter, q translationQuota) {
	if q.Premium {
		return
	}
	w.Header().Set("X-Translations-Used", strconv.Itoa(q.Used))
	w.Header().Set("X-Translations-Limit", strconv.Itoa(q.Limit))
	w.Header().Set("X-Translations-Bonus", strconv.Itoa(q.Bonus))
}
