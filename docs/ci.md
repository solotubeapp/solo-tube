# How code gets into main

Agreed with Quoc on 2026-12-19: catch bugs when the code is written, keep review rounds
small, merge often.

## Branches

- `main` is always green and deployable. Nobody pushes to it directly.
- One short branch per feature or fix (`claude/<topic>`), cut from the latest `main`.
  Keep it small: a day of work at most, one feature. Big features land in slices behind
  a flag rather than as one long-lived branch.
- Push early and often: every push runs the full test set (below) on the branch.
- Open a pull request into `main` when the branch is ready; merge it (squash) as soon as
  "ci-required" is green and the one independent review round is done. Then delete
  the branch and cut the next one from the new `main`.
- A branch behind `main` must be updated (merge `main` in) before it merges, so the
  checks ran on what `main` will actually contain.

## The test set (`.github/workflows/ci.yml`)

Runs on every push to every branch. Only the parts the branch changed (against `main`)
run; on `main` everything runs. One check, **ci-required**, sums it up, and `main`
requires it.

| Part | What | Where |
|---|---|---|
| always | unit tests of the CI tools; migration lint (versions unique and in order, ones on `main` never edited); content data lint (subtitles: no zero-length, overlapping or untranslated cues, few long lines; dictionary: keys are lemmas, forms resolve, audio exists, initialisms and "I" in capitals) | `qa/`, `tools/ci/` |
| backend | `go vet`, `go test -race`, coverage gate, build | ubuntu + Postgres (pgvector) + Redis |
| app | `flutter analyze`, `flutter test --coverage` + gate; web build (own job, so a coverage gap never hides the device lanes); Android APK builds | ubuntu |
| app framing | every screen of `qa/devices.json`: watch, fullscreen, rotate | Chromium, 3 parallel jobs |
| app Android | emulator (Pixel 7, API 35) walkthrough + Chrome Pixel 7 player flow | `android.yml`; on branches only for player / page-shell changes, always on main |
| app Safari | iPhone + iPad portrait/landscape, real Mobile Safari in the iOS Simulator: no YouTube UI over the player | `sim-gate.yml`, macOS; same rule |
| sites | lint, typecheck, vitest with 100 % thresholds, both builds | ubuntu |
| sites e2e | web user flows (all engines/devices), landing, and the web screen matrix in Chrome, Firefox, Safari (WebKit): framing, page audit, behaviour (below) | ubuntu |

### Screens (`qa/devices.json`)

iPhone SE, iPhone 15 (portrait, landscape), Pixel 7 (portrait, landscape), iPad Pro 11
(portrait, landscape), desktop windows 1024x768, 1280x720, 1366x768, 1440x900,
1512x982, 1728x1117, 1920x1080, 2560x1440, 3440x1440 (ultrawide), 800x1000 (narrow),
1600x600 (short). Add a size there and every matrix picks it up.

### Video framing check (`qa/testcard.mjs`)

YouTube can't play on CI runners (bot check), so the embed is replaced by a test card:
a 16:9 picture fitted in the frame exactly as YouTube fits a video, with a coloured
stripe on each edge. Each screenshot is measured: all four stripes at full thickness
(nothing cut), 16:9 (not stretched), and no black bands around the picture inline; in
fullscreen the picture fills one axis and is centred. The app's own buttons and
subtitles over the picture are fine.

Known problems that someone owns go in `qa/known-issues.json`: reported as "known", not
failing. Remove the entry with the fix.

### Web screen matrix (`web/playwright.matrix.config.ts`)

Every screen of `qa/devices.json` × engine, against the built site with the YouTube
stand-in (`web/e2e/fake-youtube.js`: plays on a wall clock, refuses to play without a
user gesture like Chrome and Safari, draws the test card):

- `framing.spec.ts`: the test card inline and in fullscreen, as above.
- `audit.spec.ts`: every page (English and Vietnamese): no sideways scroll, no control
  sticking out of the screen, no cut-off text on buttons, tabs and headings, touch
  targets at least 24 px, no page errors, console errors or unhandled rejections;
  keyboard Tab walk on desktop (never into the iframe, never hidden or under the header);
  axe accessibility in dark and light themes.
- `behaviour.spec.ts`: resizing across every breakpoint / turning the device keeps the
  same video playing from the same moment; the word card stays on screen, off the
  tapped word, and inside the player in fullscreen; on phones Back closes the word sheet
  first; a wrong id shows "not found"; autoplay starts the next video by itself.

### Rule: every bug found by hand gets a check

When an independent agent or a person finds a bug that a machine could have seen, the
fix comes with a test that fails without it (unit test, or a check above). Past bugs and
which check covers them: `/mnt/project-files/ci/bug-catalog.md`.

### Unit-test coverage

Target 100 % everywhere, no ignore comments to dodge it (device-only code goes behind
thin interfaces that tests fake). `tools/ci/coverage-gate.mjs` checks Go and Flutter;
the web and landing vitest configs have 100 % thresholds.

- New code: every line a branch adds or changes must be covered, always.
- A part still on its way to 100 % has a floor in `tools/ci/coverage-floor.json`. The
  total may not drop below it, and when it rises by more than 0.1 the same change must
  raise the floor (a ratchet). At 100 the gate is exact.
- `coverage:ignore` comments are listed as gaps (and fail once the floor is 100, or when
  a branch adds one). `*_web.dart` files (they need a browser) are left to the browser
  lanes.

## Deploys

`websites.yml` deploys the landing site and the web app on every push to `main`
(already tested by ci.yml), then checks the live sites (Playwright all engines + real
desktop Safari). `web-preview.yml` (app web preview) is manual: run it with deploy=true.
`landing-qa.yml` is manual too (ci.yml runs its Playwright checks on every push).

## Main's protection (GitHub settings)

Branch protection on `main`: pull request required, status check `ci-required`
required and the branch up to date, no force pushes, no deletion.
