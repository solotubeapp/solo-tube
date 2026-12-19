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
// Every lookup that returns a translation counts, whatever the app says it is for;
// only src=audio (pronunciation) is free, and it gets the entry without the
// translation (store.DictEntry.AudioOnly).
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
// has room (ARGV[4] == '1': always). Returns {state, words in the set}: state 1 = the
// word was already in the set (free), 2 = this call added it, 0 = no room (not added).
var translateTake = redis.NewScript(`
if redis.call('SISMEMBER', KEYS[1], ARGV[1]) == 1 then
  return {1, redis.call('SCARD', KEYS[1])}
end
local n = redis.call('SCARD', KEYS[1])
if n < tonumber(ARGV[2]) or ARGV[4] == '1' then
  redis.call('SADD', KEYS[1], ARGV[1])
  redis.call('EXPIRE', KEYS[1], ARGV[3])
  return {2, n + 1}
end
return {0, n}
`)

const (
	takeFree  = 1
	takeAdded = 2
)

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

// translationCharge is a counted translation, undone by refund when the lookup it
// paid for fails (the learner is not charged for a word that could not be shown).
type translationCharge struct {
	key, word   string
	added, paid bool // the word joined today's set / a bonus translation paid for it
}

// spendTranslation counts a translation of word before the dictionary is asked.
// ok=false: the Free translations and the bonus are used up (nothing was counted).
//
// Past the daily words a bonus pays for the word. The word joins today's set first and
// only the request that added it spends the bonus (one atomic UPDATE): concurrent taps
// of the same new word pay once, and if the spend fails the word leaves the set again.
func (s *Server) spendTranslation(r *http.Request, word string, offset int) (q translationQuota, ch translationCharge, ok bool, err error) {
	premium, err := s.premium(r)
	if err != nil {
		return q, ch, false, err
	}
	if premium {
		return translationQuota{Premium: true}, ch, true, nil
	}
	ctx, uid, now := r.Context(), caller(r).ID, time.Now()
	day := s.translateDay(ctx, uid, offset, now)
	q = translationQuota{Day: day.Format(time.DateOnly), Limit: TranslationsFreePerDay}
	key, ttl := translateKey(uid, day), strconv.Itoa(int((48 * time.Hour).Seconds()))
	ch = translationCharge{key: key, word: word}
	res, rerr := translateTake.Run(ctx, s.Redis, []string{key}, word, TranslationsFreePerDay, ttl, "0").Int64Slice()
	if rerr != nil || len(res) != 2 {
		s.Log.Warn("translation quota unavailable (allowing)", "err", rerr)
		return q, ch, true, nil
	}
	q.Used = int(res[1])
	if res[0] != 0 {
		ch.added = res[0] == takeAdded
		q.Bonus, err = s.Store.BonusTranslations(ctx, uid)
		return q, ch, true, err
	}
	// Daily words used up: the word joins the set, and a bonus translation pays for it.
	res, rerr = translateTake.Run(ctx, s.Redis, []string{key}, word, TranslationsFreePerDay, ttl, "1").Int64Slice()
	if rerr != nil || len(res) != 2 {
		s.Log.Warn("translation quota unavailable (allowing)", "err", rerr)
		return q, ch, true, nil
	}
	q.Used = int(res[1])
	if res[0] == takeFree { // a concurrent tap of the same word paid for it
		q.Bonus, err = s.Store.BonusTranslations(ctx, uid)
		return q, ch, true, err
	}
	left, spent, err := s.Store.SpendBonusTranslation(ctx, uid)
	if err != nil || !spent {
		s.Redis.SRem(context.WithoutCancel(ctx), key, word)
		q.Used--
		return q, translationCharge{}, false, err
	}
	ch.added, ch.paid, q.Bonus = true, true, left
	return q, ch, true, nil
}

// refund undoes a charge whose lookup failed.
func (s *Server) refund(ctx context.Context, user uuid.UUID, ch translationCharge) {
	ctx = context.WithoutCancel(ctx)
	if ch.added {
		s.Redis.SRem(ctx, ch.key, ch.word)
	}
	if ch.paid {
		if err := s.Store.AddBonusTranslations(ctx, user, 1); err != nil {
			s.Log.Warn("refund bonus translation", "err", err)
		}
	}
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
