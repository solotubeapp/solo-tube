# Solo Tube backend (Go)

One Go module, four binaries:

| binary | runs on | job |
|---|---|---|
| `cmd/api` | cloud, N replicas | JSON API for the app and web (`/v1/...`), edge endpoints (`/internal/edge/...`) |
| `cmd/worker` | cloud, N replicas | Asynq jobs: crawl channels, process videos, trending, sweeps |
| `cmd/edge` | a home machine | YouTube blocks datacenter IPs: leases queued videos, yt-dlp temp audio, Whisper large-v3 (Groq), uploads the transcript, deletes the audio |
| `cmd/stctl` | operator | migrate, import channels, crawl, add video, import transcript, process, status, import-batch |
| `cmd/batch` | the home Mac, hourly (launchd) | the whole pipeline without Postgres/Redis, inside the free quotas; results as JSON files |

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

## Home pipeline inside the free quotas (`cmd/batch`)

Until the cloud backend runs, subtitles are made on the home Mac by `batch`, started every
hour by launchd (`deploy/mac/com.solotube.batch.plist`, installed by
`deploy/mac/install-batch.sh`). Data lives in `~/SoloTubeData` (see `internal/batch`):
`queue.json` (selected videos), `state.json` (stages, quota buckets, daily stats),
`videos/<id>/transcript.json` and `result.json`, `logs/`.

- `batch select -csv channels.csv -top 20 -per 18`: top 20 channels per topic, each
  channel's 18 most viewed eligible uploads (1–40 min, no Shorts/live/kids), ordered so
  the 10 topics take turns.
- `batch run`: translate what is transcribed, then transcribe in queue order. Groq free
  tier on this account (headers): 1800 audio s/hour, 100 requests/day; docs: 7200 audio
  s/day. Each is a token bucket kept in `state.json` and synced from Groq's headers; a
  video starts only when the day bucket holds all of it. Audio goes to a temp folder,
  16 kHz mono Opus, ~10-minute chunks cut in silences, deleted on return. Gemini (3.1
  Flash-Lite free tier: 15 RPM, 500 RPD) goes through `batch.GeminiGate`: 12 RPM pacing,
  480/day cap counted per HTTP attempt, stops on Google's daily 429.
- QA gate as in the worker: `ready` or `needs_review`.
- `batch status`: counts, quota levels, last 7 days. `batch retry failed` puts failed videos back.
- Network trouble (YouTube, Groq, Gemini unreachable) ends the run without charging the
  video an attempt; a transcribed video is never re-transcribed, and finished chunks and
  translations are cached so a crash costs no quota.
- `stctl import-batch [-dict] ~/SoloTubeData`: load results into Postgres later.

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
