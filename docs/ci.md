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
| always | framing measurer, device list, coverage gate unit tests | `qa/`, `tools/ci/` |
| backend | `go vet`, `go test -race`, coverage gate, build | ubuntu + Postgres (pgvector) + Redis |
| app | `flutter analyze`, `flutter test --coverage` + gate, web build, Android APK builds | ubuntu |
| app framing | every screen of `qa/devices.json`: watch, fullscreen, rotate | Chromium, 3 parallel jobs |
| app Android | emulator (Pixel 7, API 35) walkthrough + Chrome Pixel 7 player flow | `android.yml`; on branches only for player / page-shell changes, always on main |
| app Safari | iPhone + iPad portrait/landscape, real Mobile Safari in the iOS Simulator: no YouTube UI over the player | `sim-gate.yml`, macOS; same rule |
| sites | lint, typecheck, vitest with 100 % thresholds, both builds | ubuntu |
| sites e2e | web user flows (all engines/devices), landing, web framing matrix in Chrome, Firefox, Safari (WebKit) | ubuntu |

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

`web-preview.yml` (app web preview) and `websites.yml` (landing + web app, then checks
of the deployed sites) deploy from `main`; each runs its own build and gates before it
deploys.

## Main's protection (GitHub settings)

Branch protection on `main`: pull request required, status check `ci-required`
required and the branch up to date, no force pushes, no deletion.
