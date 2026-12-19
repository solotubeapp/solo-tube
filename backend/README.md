# Solo Tube backend (Go)

One Go module, four binaries:

| binary | runs on | job |
|---|---|---|
| `cmd/api` | cloud, N replicas | JSON API for the app and web (`/v1/...`), edge endpoints (`/internal/edge/...`) |
| `cmd/worker` | cloud, N replicas | Asynq jobs: crawl channels, process videos, trending, sweeps |
| `cmd/edge` | a home machine | YouTube blocks datacenter IPs: leases queued videos, yt-dlp temp audio, Whisper large-v3 (Groq), uploads the transcript, deletes the audio |
| `cmd/stctl` | operator | migrate, import channels, crawl, add video, import transcript, process, status |

## Pipeline

```
crawl (YouTube Data API: metadata, eligibility 1–40 min, no Shorts/live/kids)  -> queued_audio
edge: yt-dlp audio -> 16 kHz mono Opus -> Whisper large-v3 (word timestamps)   -> transcribed
worker: cut cues (≤84 chars, 1–7 s, sentence-aware) -> QA
        -> translate (Gemini 3.1 Flash-Lite, prompt E: 50-cue chunks, full transcript as context,
           English echo check against shifted lines, fill pass, editor/meaning pass) -> QA
        -> level (CEFR + speech rate), 1–3 of the 9 topics with weights, tags, embedding (768-d)
        -> dictionary prefill for every word -> ready | needs_review (QA < 0.8)
```

Audio and video are never stored. Playback is the official embedded player.

Topics: 9 (Business, Tech, Science, Daily Life, Travel, Food, Movie Reviews, History,
Entertainment). "TV Shows" (id 7) was retired by migration 00016: the row stays with
`topics.retired_at` set, nothing lists or accepts it, and a trigger refuses new rows on it.
Channels are seeded from the research sheet, 10 per topic for now (TV rows are skipped):

```sh
go run ./cmd/stctl import-channels -csv channels.csv          # -top N to seed more per topic
```

## Run locally

```sh
docker compose -f ../deploy/docker-compose.yml up -d postgres redis
cp .env.example .env   # fill keys
go run ./cmd/stctl migrate
go run ./cmd/stctl add-video XBk9KywTIgk
go run ./cmd/stctl import-transcript XBk9KywTIgk groq.json   # or run cmd/edge
go run ./cmd/stctl process XBk9KywTIgk
APP_ENV=dev AUTH_DEV_BYPASS=true go run ./cmd/api
curl -H 'Authorization: Bearer dev:me' localhost:8080/v1/feed/for_you
```

## Pronunciation (tips + Kokoro audio)

Every dictionary word has a Vietnamese pronunciation tip and four pre-generated clips
(US `af_heart`, UK `bf_emma`, and both at Slow = 0.7x), made offline by `tools/tts` (Kokoro,
Apache-2.0; no runtime TTS API). Tips (and IPA corrections) live in
`data/pron_tips/<lang>.jsonl` (`lemma, tip, ipa_us?, ipa_uk?, pos?, meaning?, definition?, source, version`).
`pos`/`meaning`/`definition` are hand-written corrections for entries the generator wrote for
an inflected form (country = "các quốc gia", say = "đang nói"); an imported meaning makes the
entry curated, so later LLM generations never overwrite it.

```sh
# 1. render the clips (see tools/tts/README.md), 2. upload <audio root>/v1/ to the bucket:
aws s3 sync --content-type audio/mpeg --cache-control "public, max-age=31536000, immutable" \
  out/audio/v1 s3://<bucket>/audio/v1      # any S3-compatible store (R2, GCS interop, MinIO)
# 3. write tips, IPA and meaning fixes and clip URLs into dictionary_entries
AUDIO_BASE_URL=https://cdn.watchsolotube.com/audio \
go run ./cmd/stctl import-pronunciation -tips data/pron_tips/vi.jsonl -manifest out/audio/v1/manifest.json
```

The API returns `audio_us`/`audio_uk` and the derived `audio_us_slow`/`audio_uk_slow`
(`us.mp3` -> `us-slow.mp3`; omitted when there is no audio); `stctl export-static` includes
them in `dict.<lang>.json`. Clip paths carry the render version (`v1/`), so re-rendering into
`v2/` and re-importing never serves a stale cached clip. Words generated later by the LLM have
no clips until the next render; the app then falls back to the device voice.

## Premium and In-App Purchase (wave 3)

Premium is sold only as auto-renewable subscriptions in the stores (`solotube.premium.6m`,
`solotube.premium.12m`, one subscription group, 7-day free trial configured in the stores).

- The app sends each purchase/restore to `POST /v1/iap/apple` (StoreKit 2 signed transaction:
  x5c chain verified to the embedded, fingerprint-pinned Apple Root CA - G3, ES256 signature
  checked) or `POST /v1/iap/google` (Play Developer API `purchases.subscriptionsv2.get`, then
  acknowledged). It finishes the store transaction only after a 200.
- Store notifications keep Premium in sync without the app: App Store Server Notifications V2 at
  `POST /webhooks/apple`, Google RTDN through an authenticated Pub/Sub push subscription at
  `POST /webhooks/google` (OIDC token checked, or `?token=` when OIDC is not used).
- `subscriptions` holds one row per store chain (unique per platform + original transaction id /
  purchase token); `users.premium_until` is recomputed from it (renewals, expiry, grace period,
  billing retry, account hold, refunds/revocations, Google upgrades/downgrades). Older store
  states never overwrite newer ones. A purchase belongs to one account: another signed-in account
  gets `409 purchase_owned`; a guest's purchase moves to the account that signs in or restores it.
- Premium applies on at most 3 devices (`X-Device-Id` + the install's secret `X-Device-Key`,
  whose hash is bound to the device row the first time it is seen; an id sent without its key
  counts as no device; `user_devices.premium_at`). Clients only see opaque device handles
  (`store.DeviceHandle`), never raw ids. The 4th device gets `entitlement.device = "limit"` (the
  app shows DeviceLimit) without taking any lock; `DELETE /v1/me/devices/{handle}?claim=1` moves
  the slot (3 removals per 30 days); a removed device is Free from its next request but keeps its
  notifications (`premium_removed_*` is apart from the push columns). Devices unused for 60 days
  lose their slot in the hourly maintenance; an account keeps at most 20 device rows. Residual
  risk: whoever copies both the id and the key out of an install (easy from a browser's
  localStorage) can share that one slot.
- Free limits the server owns: 20 translations a day (`/v1/dictionary/{word}`, distinct words
  per learner-local day in Redis; every lookup counts whatever `src` says, except `src=audio`,
  which returns the entry without its translation; checked before the dictionary is asked and
  given back when the lookup fails) plus `users.bonus_translations` (referral rewards, spent with
  one atomic UPDATE by the request that added the word), AI explain (5 lifetime, Premium hidden
  cap 100/day), dictation 5/day, 50 saved words; detailed stats (`GET /v1/me/stats`) are
  Premium-only.
- Invites (`POST /v1/referral/redeem`): the friend gets +100 at once; the inviter's +100 is paid
  once the friend has watched 10 minutes or saved 3 words (hourly job, or the inviter's Invite
  screen), at most 10 per day, one per client IP per day, 50 in all. An install id is required.
- Without store credentials the endpoints answer `503 iap_unavailable` (see `.env.example`);
  tests use a generated certificate chain and a fake Play API (`internal/iap/iaptest`).

## Tests

```sh
go test ./...                                   # unit tests
TEST_DATABASE_URL=postgres://solotube:solotube@localhost:5432/solotube_test?sslmode=disable \
TEST_REDIS_URL=redis://localhost:6379/15 go test ./internal/httpapi/   # API integration
SOLOTUBE_STT_DIR=/path/to/groq-json go test -run Real -v ./internal/segment/
SOLOTUBE_LIVE=1 GEMINI_API_KEY=... go test -run Live -v ./internal/dict/
```

## Scale notes

- API and worker are stateless; Postgres (pgvector HNSW) and Redis are the only state.
- Feeds: candidates from SQL (level band, topics, follows, vector similarity), ranked in Go,
  stored as a list in Redis for 30 min; pages read from Redis. A learner's For You list is
  reused for Home opens for `FEED_CACHE_TTL` (5 min) and dropped at once on follows,
  feedback, finished videos and profile changes. A sample (`REC_LOG_SAMPLE`, 5%) of the
  rankings, top 100 items, is logged in `rec_requests` for offline evaluation.
- Subtitles: the whole track needs the app's token (guests have one) and is served
  `Cache-Control: private` + ETag; without a token the endpoint gives a 90-second public
  preview (the web site's video pages). Each account and each IP can read the subtitles of
  at most `SUBTITLE_VIDEOS_PER_USER_DAY` / `SUBTITLE_VIDEOS_PER_IP_DAY` different videos a
  day, so the translated catalog cannot be bulk-copied.
- `events` and `rec_requests` are partitioned by month; the hourly maintenance job keeps 3
  months of partitions ready and drops months past `EVENTS_RETENTION_DAYS` (400) /
  `REC_REQUESTS_RETENTION_DAYS` (90). Client events are deduplicated by id in Redis.
- Rate limits are fixed windows in Redis, each counter created with its expiry in one Lua
  script. Email codes: 5 an hour and 10 a day per address, 5/20 per IP; wrong codes lock
  the address (from 8 wrong codes) and the IP (from 30) for 15 min, then 1 h, 4 h, 16 h, 24 h.
- The API keeps verified users and devices in a sharded LRU (5 min TTL, 256k entries per
  instance); a miss reads the user and writes only when something changed or
  `last_seen_at` is over 10 minutes old, and concurrent misses share one lookup.
- `DELETE /v1/me` revokes Sign in with Apple tokens (when configured; needs a fresh
  authorization code from the app), deletes our data, then the Firebase user; each failed
  step answers its own error code and the request is safe to retry.
- A video is processed once, for everyone; each tap on a word is one indexed read.
