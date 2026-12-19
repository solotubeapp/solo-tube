# Solo Tube app (Flutter: iOS, Android, web)

Learn English from YouTube videos with bilingual subtitles (EN + native language) and
tap-to-translate. UI is English; the native language drives subtitles and the dictionary.

## Layout

- `lib/core` config (`--dart-define`s), Riverpod providers, event logger
- `lib/data` repository interface, API client (`ApiRepository`), offline snapshot (`StaticRepository`), on-device store
- `lib/auth` Firebase auth (guest -> Google / Apple / email code, guest merge) and a local guest-only fallback
- `lib/l10n` the first run's strings in the learner's native language (`OnboardingStrings`: one class per language, English fallback) and the languages offered; the first run opens the native language picker, then Welcome and the steps in that language. The rest of the UI is English
- `lib/features` onboarding, home feeds, player (session, subtitle band, transcript, fullscreen overlay), word sheet, words, profile
- `lib/theme`, `lib/widgets` brand tokens (dark + light palettes), shared widgets

## Run

```sh
flutter pub get
flutter test && flutter analyze

# Against the Go API (backend/README.md); dev auth works when the build has no Firebase config
# (debug builds only: release builds without Firebase stop at start with a message).
flutter run --dart-define=API_BASE=http://localhost:8080
# Android emulator: the host machine is 10.0.2.2 (the default API_BASE on Android).
# Debug builds allow plain HTTP to 10.0.2.2 / localhost / 127.0.0.1 only
# (android/app/src/debug/res/xml/network_security_config.xml).
flutter run -d emulator-5554
# A USB phone: forward the port, then use localhost.
adb reverse tcp:8080 tcp:8080 && flutter run --dart-define=API_BASE=http://localhost:8080

# Web preview from a static snapshot (no backend): export it with
#   stctl export-static -out build/web/data   (after the build below)
flutter build web --release --dart-define=DATA_SOURCE=static
```

Static mode is guest-only and keeps progress, saved words and follows on the device.
On the web the YouTube iframe captures clicks, so widgets drawn over the video are wrapped
in `PointerInterceptor`.

## Firebase (sign-in and push on Android and iOS)

Firebase project: **solotube-app** (the backend verifies its ID tokens:
`FIREBASE_PROJECT_ID` in `backend/.env`). Without a Firebase config a native *release*
build shows "Solo Tube can't start" instead of running as an anonymous guest (that would
sell Premium to unrecoverable guests and never register a push token). Debug builds
fall back to dev guest tokens.

### What to create in the Firebase / Google Cloud console

1. **Android app** in project solotube-app, package name `com.solotube.solo_tube`
   (must match `applicationId`; never change it after the first Play upload). Add the
   **SHA-1 and SHA-256** fingerprints of every key that signs a build that signs in with
   Google:
   - the debug key of each developer machine:
     `keytool -list -v -keystore ~/.android/debug.keystore -alias androiddebugkey -storepass android -keypass android`
   - the upload key (below): `keytool -list -v -keystore <upload-keystore.jks> -alias upload`
   - the **Play App Signing** key: Play Console > the app > Test and release > Setup >
     App signing > "App signing key certificate" (Play re-signs the bundles users get,
     so Google sign-in fails in Play builds without this one).

   The SHA-256 of the Play App Signing key (and optionally the upload key) also goes in
   the API's `ANDROID_CERT_SHA256` for app links (`deploy/links/README.md`).
2. **iOS app**, bundle id `com.solotube.soloTube`, with the App Store ID and Team ID once
   known. For push, upload the APNs auth key (.p8) under Project settings > Cloud
   Messaging > Apple app configuration.
3. **Authentication** > Sign-in method: enable Anonymous, Google, Apple and Email link /
   the providers the app offers.
4. **OAuth web client**: enabling Google sign-in creates "Web client (auto created by
   Google Service)" in Google Cloud console > APIs & Services > Credentials. Its client
   id (`…apps.googleusercontent.com`) is the `serverClientId` Android needs to get an ID
   token Firebase accepts (`GOOGLE_SERVER_CLIENT_ID`; google-services.json carries it as
   `default_web_client_id` too, once the SHA-1s are added). The OAuth consent screen
   must be published (not "Testing") for public users.

### Configuring a build: files or --dart-define

Either:

- **Files** from the console: `android/app/google-services.json` (the Gradle build
  applies the `com.google.gms.google-services` plugin only when this file exists) and
  `ios/Runner/GoogleService-Info.plist` (add it to the Runner target in Xcode). They hold
  public identifiers, not secrets; commit them or drop them in during CI.
- **--dart-define** values (no files; `lib/firebase_options.dart`). A value set this way
  wins over the files:

  | Define | Where to find it |
  | --- | --- |
  | `FIREBASE_PROJECT_ID` | `solotube-app` (the default) |
  | `FIREBASE_MESSAGING_SENDER_ID` | Project settings > Cloud Messaging > Sender ID (project number) |
  | `FIREBASE_STORAGE_BUCKET` | Project settings > General (optional) |
  | `FIREBASE_ANDROID_APP_ID`, `FIREBASE_API_KEY_ANDROID` | Project settings > Your apps > Android (`1:…:android:…`, `AIza…`) |
  | `FIREBASE_IOS_APP_ID`, `FIREBASE_API_KEY_IOS`, `IOS_BUNDLE_ID` | Project settings > Your apps > iOS |
  | `GOOGLE_SERVER_CLIENT_ID` | the OAuth *web* client id above (Android Google sign-in) |
  | `GOOGLE_IOS_CLIENT_ID` | `CLIENT_ID` of the iOS app's GoogleService-Info.plist |

  Put them in a file and pass `--dart-define-from-file=firebase.json` (keep that file out
  of git if you prefer).

iOS Google sign-in also needs the URL scheme: add the iOS client's *reversed* client id
(`REVERSED_CLIENT_ID` in GoogleService-Info.plist, `com.googleusercontent.apps.…`) under
Runner > Info > URL Types, and push needs the Push Notifications capability.

## Android release

- `applicationId` / `namespace`: `com.solotube.solo_tube`. App label "Solo Tube".
- **Upload key** (once; keep the .jks and passwords in the team's password manager,
  never in git; `*.jks`, `*.keystore` and `key.properties` are git-ignored):

  ```sh
  keytool -genkeypair -v -keystore ~/solotube-upload.jks -storetype JKS \
    -keyalg RSA -keysize 2048 -validity 10000 -alias upload
  ```

  Then create `android/key.properties`:

  ```properties
  storeFile=/home/you/solotube-upload.jks
  storePassword=...
  keyAlias=upload
  keyPassword=...
  ```

  (`storeFile` is absolute or relative to `android/`.) Enrol in Play App Signing when
  creating the app in Play Console; Play keeps the app signing key, you keep the upload key.
- Build: `flutter build appbundle --release --dart-define=API_BASE=https://… <Firebase defines>`.
- Release preflight (`android/app/release_preflight.gradle.kts`): before compiling, a
  release build checks the upload key (`key.properties`), the Firebase config
  (`google-services.json`, or `FIREBASE_ANDROID_APP_ID`, `FIREBASE_API_KEY_ANDROID`,
  `FIREBASE_MESSAGING_SENDER_ID`) and Google sign-in (`google-services.json`, or
  `GOOGLE_SERVER_CLIENT_ID`), the backend (an `https://` `API_BASE`, else the app would
  call the emulator's `http://10.0.2.2:8080`) and share links (`SHARE_BASE`, https, on the
  same host as `-Psolotube.linkHost`); `DATA_SOURCE=static` needs no Firebase and no
  backend. Tests: `android/test/release_preflight_test.sh` (Gradle and a JDK). An **app bundle**
  fails when anything is missing (it only goes to Play); `RELEASE_STRICT=0` builds it
  anyway for a local experiment. An **APK** (`flutter run --release` on your own phone)
  only prints a loud warning and is signed with the debug key, unless `RELEASE_STRICT=1`
  (CI), which makes it fail too.
- Backups: Auto Backup and device transfer copy only the learner's preferences
  (`FlutterSharedPreferences.xml`). The device id/key and the guest id of builds without
  Firebase (`solotube_install.xml`), Firebase Auth's session and FCM data stay on the old
  phone, so a restored install counts as a new device and signs in again
  (`res/xml/data_extraction_rules.xml`, `full_backup_content.xml`). An update from a
  build that kept them in the main preferences moves them over (the same phone:
  `lastUpdateTime` after `firstInstallTime`, `LocalStore.open`). Test: `adb shell bmgr backupnow com.solotube.solo_tube`,
  reinstall, `adb shell bmgr restore com.solotube.solo_tube`.
- Large screens: Android 16 ignores the portrait lock at 600 dp and wider; the app shows
  a centered 600 dp column there (`NativeWidthCap` in app.dart) and the players never
  go fullscreen on rotation. Check on a tablet / Pixel Fold emulator.

## Icons and splash

`python3 tool/gen_icons.py` regenerates, from `assets/icon-1024.png`: the Android
launcher icon (legacy + adaptive with a monochrome layer for themed icons), the white
notification icon (`ic_stat_solotube`, also FCM's default), the splash images (Android
12+ splash API and the older layer-list, both on the brand background #212121), the
iOS app icons (opaque, full bleed) and the iOS launch logo.
