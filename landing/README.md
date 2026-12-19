# Solo Tube web

The public website: the landing page (`/`, Vietnamese at `/vi`), server-rendered SEO pages
for videos, channels and topics, the legal pages the stores require, `sitemap.xml`,
`robots.txt` and Open Graph images. Next.js (App Router, TypeScript strict, CSS Modules).

The interactive player is **not** here: every "Open in Solo Tube" link goes to the Flutter
web app at `$APP_BASE/watch/<id>`. The site never hosts or proxies YouTube media;
thumbnails load straight from `i.ytimg.com`, and JSON-LD points `embedUrl` at
`youtube-nocookie.com`.

## Run

```bash
npm ci
npm run dev                 # http://localhost:3000
npm run build && npm start  # production build
```

Without `API_BASE` the catalog pages read the static preview export in
`../deploy/web-preview/data` (6 videos), so the site builds and runs with no backend.

## Environment

| Variable | Default | Used for |
| --- | --- | --- |
| `SITE_BASE` | `https://solotube-preview.web.app` | Canonical URLs, sitemap, Open Graph. Set to `https://watchsolotube.com` once the domain is live. |
| `APP_BASE` | `https://solotube-preview.web.app` | Flutter web app: `/watch/<id>`, `/channel/<id>`, "Open web app". |
| `API_BASE` | _(empty)_ | Go API origin, e.g. `https://api.watchsolotube.com`. Empty = static fallback. When set, `/i/*`, `/s/*` and `/.well-known/*` are also rewritten to the API (invite/share links, app links). |
| `STATIC_DATA_DIR` | `../deploy/web-preview/data` | Folder with `catalog.json` and `subs/` for the fallback. |
| `APP_STORE_URL` | _(empty)_ | App Store listing. Empty shows a "Coming soon" badge. |
| `PLAY_STORE_URL` | _(empty)_ | Google Play listing. Empty shows a "Coming soon" badge. |
| `SUPPORT_EMAIL` | `support@watchsolotube.com` | Contact on Privacy, Terms, Support and Delete account. |

Static pages (landing, legal) read these at **build time**; catalog pages are regenerated
hourly (ISR) and read `API_BASE` at run time. Rebuild after changing the public URLs.
When the store listings go live, replace the placeholder badges in
`src/components/StoreBadges.tsx` with Apple's and Google's official badge artwork.

## Data

The API side is `backend/internal/httpapi/seo.go` (public, cacheable, no auth, no user data):

- `GET /v1/public/videos/{id}`: video detail
- `GET /v1/public/channels/{id}`: channel and its 48 latest videos
- `GET /v1/public/topics/{slug}`: topic and its 48 most popular videos
- `GET /v1/public/sitemap`: video, channel and topic ids (cached 30 min in Redis)
- plus the existing `GET /v1/videos/{id}/subtitles` and `GET /v1/topics`

`src/lib/catalog.ts` picks `api-source.ts` or `static-source.ts`; both return the same
types (`src/lib/types.ts`). `src/content/demo.json` (hero demo) and `public/demo/*.mp3`
were extracted from the preview export; `src/content/landing.ts` holds the EN and VI copy.

## Routes

| Route | |
| --- | --- |
| `/`, `/vi` | Landing (EN, VI) |
| `/videos/[id]` | Video: level, topics, bilingual transcript excerpt, VideoObject + BreadcrumbList JSON-LD, OG image |
| `/channels/[id]` | Channel and its videos |
| `/topics/[slug]` | Topic and its videos |
| `/privacy`, `/terms`, `/support`, `/delete-account` | Store-required pages |
| `/sitemap.xml`, `/robots.txt` | SEO |

## Checks

```bash
npm run lint && npm run typecheck
npm test                         # vitest: data sources, SEO and format helpers
npm run build && npm run test:e2e  # Playwright (Chromium): iPhone 15 and 1440x900
```

## Docker

Standalone output, built from the repository root (the fallback catalog is copied in):

```bash
docker build -f web/Dockerfile -t solotube-web \
  --build-arg SITE_BASE=https://watchsolotube.com \
  --build-arg APP_BASE=https://watchsolotube.com \
  --build-arg API_BASE=https://api.watchsolotube.com .
docker run -p 3000:3000 solotube-web
```

Put Cloudflare in front; pages send `s-maxage`/ISR cache headers and static assets are
immutable. The build downloads the Inter font from Google Fonts (next/font), so the
build needs internet access.
