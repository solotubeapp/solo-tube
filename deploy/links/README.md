# Share links, invites and app links

Short share links (`/s/<id>`), invite links (`/i/<code>`) and the universal links /
app links that open them in the app. All of it is wired to a configurable host. The
preview default is `solotube-preview.web.app`. Nothing here needs a secret.

## How a link travels

1. The app asks the API for a short link (`POST /v1/links`; only signed-in users and
   guests with an API session can do this). If that call fails, or the app is in static
   mode, it shares the long link instead (`<base>/watch/<id>?t=…`, `/clip/<id>`, …).
2. Someone opens `<base>/s/<id>` or `<base>/i/<code>`:
   - **App installed** (iOS Associated Domains / Android verified app links): the app
     opens and go_router handles `/s/:id` (resolved through `GET /v1/links/<id>`),
     `/i/:code` (goes to `/invite?code=` and keeps the code on the device) and
     `/clip/:id` (opens the clip first in Clips > For You).
   - **No app**: the hosting rewrite sends the request to the API, which serves the
     landing page. It has OG tags, App Store / Google Play buttons and a "Watch on web"
     link. The invite landing also stores the code in `localStorage`
     (`flutter.pending_invite`), so the web app claims it after sign-in, and it passes
     the code to Google Play as the install `referrer`.
3. Clicks are counted in Redis and flushed to Postgres in aggregate every minute
   (worker task `growth:flush_clicks`). Known bots and link-preview fetchers are not
   counted.

## What to fill in when the domain is live

Use the same host everywhere. In the examples it is `watchsolotube.com`.

| Where | Setting | Value |
| --- | --- | --- |
| API (`backend/.env`) | `SHARE_BASE_URL` | `https://watchsolotube.com` (https is required outside `APP_ENV=dev`) |
| API | `SHARE_IMAGE_URL` | optional. Defaults to `<SHARE_BASE_URL>/og/share.png`, which is `app/web/og/share.png` |
| API | `APP_STORE_URL`, `IOS_APP_STORE_ID` | App Store page and numeric id. Empty hides the button and Safari's app banner |
| API | `PLAY_STORE_URL` | Play page (defaults to the `com.solotube.solo_tube` listing) |
| API | `APPLE_TEAM_ID` | 10-character Team ID. Until set, `/.well-known/apple-app-site-association` is a 404 |
| API | `IOS_BUNDLE_ID` | defaults to `com.solotube.soloTube` |
| API | `ANDROID_PACKAGE` | defaults to `com.solotube.solo_tube` |
| API | `ANDROID_CERT_SHA256` | comma-separated SHA-256 fingerprints: the Play App Signing key, and optionally the upload key. Until set, `/.well-known/assetlinks.json` is a 404 |
| Flutter build | `--dart-define=SHARE_BASE=https://watchsolotube.com` | base of long links the app builds itself (static mode, or when the API is unreachable) |
| iOS | `app/ios/Flutter/Links.xcconfig` → `SOLOTUBE_LINK_HOST` | `watchsolotube.com` (read by `Runner.entitlements` as `applinks:$(SOLOTUBE_LINK_HOST)`) |
| iOS | Apple Developer portal | turn on the **Associated Domains** capability for the App ID, then regenerate the provisioning profiles |
| Android | Gradle property `solotube.linkHost` | `-Psolotube.linkHost=watchsolotube.com`, or put `solotube.linkHost=watchsolotube.com` in `android/gradle.properties` |
| Hosting | rewrites | see `firebase.hosting.example.json`: `/i/**`, `/s/**` and both `/.well-known/*` files go to the API service; everything else goes to the web app |

The API serves both well-known files from config, so the templates in this folder
(`apple-app-site-association.template.json`, `assetlinks.template.json`) are only for
reference, or for a host that serves static files.

### Checking it

```sh
curl -sI https://watchsolotube.com/.well-known/apple-app-site-association   # 200, application/json, no redirect
curl -s  https://watchsolotube.com/.well-known/assetlinks.json
curl -s  https://watchsolotube.com/i/ANYCODE | grep og:title
adb shell pm get-app-links com.solotube.solo_tube                          # verified for the host
```

Apple caches the AASA file through its CDN, so after changing it, reinstall the app
(or use developer mode `?mode=developer` on the entitlement) to test.

## Limits and abuse rules (server side)

- Invite redemption gives +100 bonus translations to both accounts, in one transaction,
  and is idempotent. Each account can redeem one invite, within 7 days of creating the
  account. Each inviter gets at most 50 rewarded invites. A redemption is refused when
  the claiming device belongs to the inviter or was already used to claim an invite,
  and it can't be reciprocal. Redeem calls are limited to 10/h per user and 30/h per IP.
- Creating short links is limited to 30/min and 300/day per user, and 600/h per IP.
  Links are deduplicated per creator and target. The preview text is built on the
  server from the target, never taken from the client.

## Not done yet

- **Play Install Referrer**: the landing page passes `invite=<code>` in the Play
  `referrer`, but the app doesn't read it yet (it needs the `play_install_referrer`
  plugin). Until then, a friend who installs from Play types the code in "Have a code?"
  on the Invite friends screen. On iOS there is no equivalent; the same field covers it.
- **Save image to gallery** on mobile goes through the share sheet ("Save image"), not
  a gallery plugin. On the web, "Save image" downloads the PNG.
