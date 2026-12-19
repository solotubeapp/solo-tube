# Solo Tube app (Flutter: iOS, Android, web)

Learn English from YouTube videos with bilingual subtitles (EN + native language) and
tap-to-translate. UI is English; the native language drives subtitles and the dictionary.

## Layout

- `lib/core` config (`--dart-define`s), Riverpod providers, event logger
- `lib/data` repository interface, API client (`ApiRepository`), offline snapshot (`StaticRepository`), on-device store
- `lib/auth` Firebase auth (guest -> Google / Apple / email code, guest merge) and a local guest-only fallback
- `lib/features` onboarding, home feeds, player (session, subtitle band, transcript, fullscreen overlay), word sheet, words, profile
- `lib/theme`, `lib/widgets` brand tokens (dark + light palettes), shared widgets

## Run

```sh
flutter pub get
flutter test && flutter analyze

# Against the Go API (backend/README.md); dev auth works when the platform has no Firebase config.
flutter run --dart-define=API_BASE=http://localhost:8080

# Web preview from a static snapshot (no backend): export it with
#   stctl export-static -out build/web/data   (after the build below)
flutter build web --release --dart-define=DATA_SOURCE=static
```

Static mode is guest-only and keeps progress, saved words and follows on the device.
On the web the YouTube iframe captures clicks, so widgets drawn over the video are wrapped
in `PointerInterceptor`.
