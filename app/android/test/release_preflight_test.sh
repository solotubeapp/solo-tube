#!/usr/bin/env bash
# Tests for android/app/release_preflight.gradle.kts (QA round 5 L6, round 6 N5).
#
# Each case builds a throwaway Gradle project (no Android plugin) that applies the
# preflight script, with stand-in release tasks, and checks whether a release task
# passes, warns or fails and what it reports. Needs `gradle` (8+) and a JDK on PATH;
# runs offline. Usage: android/test/release_preflight_test.sh
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
script="$here/../app/release_preflight.gradle.kts"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

fails=0
passes=0

# A project in $work/<name>: settings, an `app` project applying the preflight.
project() {
  local dir="$work/$1"
  mkdir -p "$dir/app"
  cat > "$dir/settings.gradle.kts" <<'EOF'
rootProject.name = "preflight-test"
include(":app")
EOF
  : > "$dir/build.gradle.kts"
  cp "$script" "$dir/app/release_preflight.gradle.kts"
  cat > "$dir/app/build.gradle.kts" <<'EOF'
// Stand-ins for the Android plugin's release tasks.
val preReleaseBuild = tasks.register("preReleaseBuild")
tasks.register("assembleRelease") { dependsOn(preReleaseBuild) }
tasks.register("bundleRelease") { dependsOn(preReleaseBuild) }
apply(from = "release_preflight.gradle.kts")
EOF
  echo "$dir"
}

# Flutter's -Pdart-defines: base64 KEY=VALUE entries, comma separated.
defines() {
  local out=() kv
  for kv in "$@"; do out+=("$(printf '%s' "$kv" | base64 -w0)"); done
  local IFS=,
  echo "${out[*]}"
}

# Firebase and Google sign-in defines of a complete store build.
firebase=(FIREBASE_ANDROID_APP_ID=1:2:android:3 FIREBASE_API_KEY_ANDROID=key FIREBASE_MESSAGING_SENDER_ID=2 GOOGLE_SERVER_CLIENT_ID=web.apps.googleusercontent.com)

# run <name> <expect: pass|warn|fail> <task> <grep pattern or -> [env=value...] -- [gradle args...]
run() {
  local name="$1" expect="$2" task="$3" pattern="$4"
  shift 4
  local envs=()
  while [[ $# -gt 0 && "$1" != "--" ]]; do envs+=("$1"); shift; done
  [[ $# -gt 0 ]] && shift
  local dir="$work/$name"
  local status=0 out
  out="$(cd "$dir" && env "${envs[@]}" gradle -w --offline --console=plain ":app:$task" "$@" 2>&1)" || status=$?
  local ok=1
  case "$expect" in
    pass) [[ $status -eq 0 && "$out" != *"WARNING: this release build"* ]] || ok=0 ;;
    warn) [[ $status -eq 0 && "$out" == *"WARNING: this release build"* ]] || ok=0 ;;
    fail) [[ $status -ne 0 && "$out" == *"Release preflight failed"* ]] || ok=0 ;;
  esac
  if [[ $ok -eq 1 && "$pattern" != "-" && "$out" != *"$pattern"* ]]; then ok=0; fi
  if [[ $ok -eq 1 ]]; then
    passes=$((passes + 1))
    echo "ok   $name"
  else
    fails=$((fails + 1))
    echo "FAIL $name (expected $expect${pattern:+, \"$pattern\"}; exit $status)"
    echo "$out" | sed 's/^/     /' | head -30
  fi
}

# A complete store build: upload key, Firebase, Google sign-in, an https backend.
d="$(project complete)"; touch "$d/key.properties"
run complete pass bundleRelease - -- -Pdart-defines="$(defines "${firebase[@]}" API_BASE=https://api.example.com)"

# N5: no API_BASE: the app would call the emulator's dev host.
d="$(project no-api-base)"; touch "$d/key.properties"
run no-api-base fail bundleRelease "No --dart-define API_BASE" -- -Pdart-defines="$(defines "${firebase[@]}")"

# N5: a cleartext backend is refused too.
d="$(project http-api-base)"; touch "$d/key.properties"
run http-api-base fail bundleRelease "API_BASE=http://api.example.com is not an https:// URL" -- \
  -Pdart-defines="$(defines "${firebase[@]}" API_BASE=http://api.example.com)"

# The static web-preview data source needs neither Firebase nor a backend.
d="$(project static)"; touch "$d/key.properties"
run static pass bundleRelease - -- -Pdart-defines="$(defines DATA_SOURCE=static)"

# N5: share links on one host, app links on another.
d="$(project share-host-mismatch)"; touch "$d/key.properties"
run share-host-mismatch fail bundleRelease "SHARE_BASE host watchsolotube.com differs from the app-links host solotube-preview.web.app" -- \
  -Pdart-defines="$(defines "${firebase[@]}" API_BASE=https://api.example.com SHARE_BASE=https://watchsolotube.com)"

# ... fine once -Psolotube.linkHost names the same host.
d="$(project share-host-match)"; touch "$d/key.properties"
run share-host-match pass bundleRelease - -- -Psolotube.linkHost=watchsolotube.com \
  -Pdart-defines="$(defines "${firebase[@]}" API_BASE=https://api.example.com SHARE_BASE=https://watchsolotube.com)"

# A SHARE_BASE that isn't https.
d="$(project share-http)"; touch "$d/key.properties"
run share-http fail bundleRelease "SHARE_BASE=http://solotube-preview.web.app is not an https:// URL" -- \
  -Pdart-defines="$(defines "${firebase[@]}" API_BASE=https://api.example.com SHARE_BASE=http://solotube-preview.web.app)"

# QA round 7 L9: the public site (Terms, Privacy Policy) must be https too.
d="$(project site-http)"; touch "$d/key.properties"
run site-http fail bundleRelease "SITE_BASE=http://solotube-preview.web.app is not an https:// URL" -- \
  -Pdart-defines="$(defines "${firebase[@]}" API_BASE=https://api.example.com SITE_BASE=http://solotube-preview.web.app)"
run site-http fail bundleRelease "SITE_BASE=solotube.example is not an https:// URL" -- \
  -Pdart-defines="$(defines DATA_SOURCE=static SITE_BASE=solotube.example)"
d="$(project site-https)"; touch "$d/key.properties"
run site-https pass bundleRelease - -- \
  -Pdart-defines="$(defines "${firebase[@]}" API_BASE=https://api.example.com SITE_BASE=https://watchsolotube.com)"

# Round 5 L6: no upload key, no Firebase, no Google client id, each reported.
d="$(project nothing)"
run nothing fail bundleRelease "android/key.properties not found" -- -Pdart-defines="$(defines API_BASE=https://api.example.com)"
run nothing fail bundleRelease "No Firebase config" -- -Pdart-defines="$(defines API_BASE=https://api.example.com)"
run nothing fail bundleRelease "No --dart-define GOOGLE_SERVER_CLIENT_ID" -- -Pdart-defines="$(defines API_BASE=https://api.example.com)"

# google-services.json stands in for the Firebase and Google defines.
d="$(project google-services)"; touch "$d/key.properties" "$d/app/google-services.json"
run google-services pass bundleRelease - -- -Pdart-defines="$(defines API_BASE=https://api.example.com)"

# An APK only warns, unless RELEASE_STRICT=1 (CI); RELEASE_STRICT=0 lets a bundle through.
d="$(project apk)"; touch "$d/key.properties"
run apk warn assembleRelease "No --dart-define API_BASE" -- -Pdart-defines="$(defines "${firebase[@]}")"
run apk fail assembleRelease "RELEASE_STRICT=1" RELEASE_STRICT=1 -- -Pdart-defines="$(defines "${firebase[@]}")"
run apk warn bundleRelease "No --dart-define API_BASE" RELEASE_STRICT=0 -- -Pdart-defines="$(defines "${firebase[@]}")"

echo "$passes passed, $fails failed"
[[ $fails -eq 0 ]]
