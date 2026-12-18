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
        -> level (CEFR + speech rate), 1–3 topics with weights, tags, embedding (768-d)
        -> dictionary prefill for every word -> ready | needs_review (QA < 0.8)
```

Audio and video are never stored. Playback is the official embedded player.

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
  stored as a list in Redis for 30 min; pages read from Redis. Every ranking is logged in
  `rec_requests` for offline evaluation.
- Subtitles are public and identical for every user: `Cache-Control: public` + ETag, so a CDN
  serves them.
- `events` is partitioned by month; client events are deduplicated by id in Redis.
- A video is processed once, for everyone; each tap on a word is one indexed read.
