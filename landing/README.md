# Solo Tube landing site

The marketing site: the landing page in English (`/`) and Vietnamese (`/vi`), the legal
pages the stores require (`/privacy`, `/terms`, `/support`, `/delete-account`), a 404,
`sitemap.xml`, `robots.txt` and Open Graph images. Next.js App Router, TypeScript strict,
CSS Modules, exported as a fully static site (`output: 'export'` → `out/`).

The web app (watching and learning) is a separate site (`../web`); every "Open Solo Tube"
link goes to `APP_BASE`. Design: `design/web-v2/landing` in the project files (approved
2026-12-19), with the copy rules listed at the top of `src/content/landing.ts`.

## Run

From the repository root (npm workspaces): `npm ci`, then in `landing/`:

```bash
npm run dev                 # http://localhost:3000
npm run build               # static export in out/
```

## Environment (read at build time)

| Variable | Default | Used for |
| --- | --- | --- |
| `SITE_BASE` | `https://solotube-landing.web.app` | Canonical URLs, sitemap, Open Graph |
| `APP_BASE` | `https://solotube-web.web.app` | "Open Solo Tube" links |
| `API_BASE` | _(empty)_ | Go API for the "Notify me at launch" form (`POST /v1/public/launch-notify`). Empty = preview: nothing is sent and the form says so |
| `APP_STORE_URL`, `PLAY_STORE_URL` | _(empty)_ | Store listings. Empty shows "Coming soon" badges |
| `SUPPORT_EMAIL` | `support@watchsolotube.com` | Contact on the legal pages |
| `STATIC_DATA_DIR` | `../deploy/web-preview/data` | Library export counted for "The library today" |

## Code

- `src/content/landing.ts`: all copy, EN and VI (same `Landing` type, so a missing
  translation is a type error). `src/content/demo.ts`: real library content in the shots.
- `src/components/Shots.tsx`: the desktop product shot (Watch screen in a browser frame).
  `PhoneShots.tsx`: the mobile Watch screen with the word sheet, and the Clips screen.
  Both are HTML, not screenshots: sharp, translated and themed.
- `src/components/Nav.tsx`: sticky bar and the phone menu (modal: focus trap, Escape,
  Back closes it).

## Checks

```bash
npm run lint && npm run typecheck
npm test                     # vitest, 100 % coverage required
npm run build && npm run test:e2e
```

`test:e2e` runs Playwright on desktop Chrome, Firefox and Safari (WebKit), iPhone,
iPhone SE, iPad portrait and landscape and Android (Pixel 7) against `out/`, or against a
deployed site with `E2E_BASE_URL`. `e2e/safari.mjs` drives the real Safari on macOS.
CI: `.github/workflows/websites.yml` (deploys to Firebase Hosting site
`solotube-landing`, config in `deploy/websites/firebase.json`).
