#!/usr/bin/env bash
# Runs inside reactivecircus/android-emulator-runner (emulator booted, adb connected):
# starts the host checker, runs the Android integration test, prints the verdict.
set -uo pipefail
cd "${GITHUB_WORKSPACE:-$(git rev-parse --show-toplevel)}"
E2E=deploy/web-preview/e2e/android
OUT="$PWD/$E2E/out-native"
mkdir -p "$OUT"
adb devices
adb shell getprop ro.build.version.release
adb shell wm size; adb shell wm density
adb shell dumpsys webviewupdate | grep -iE "current webview package|version" | head -3 || true

adb logcat -c || true
adb logcat -v time > "$OUT/logcat.txt" 2>&1 &
LOGCAT=$!
(cd "$E2E" && OUT="$OUT" exec node native-host.mjs) > >(sed -u 's/^/[host] /' | tee "$OUT/host.log") 2>&1 &
HOST=$!
# Background jobs keep the step's output open: without this the step waits for them
# until the job times out (seen: 20 minutes after the verdict).
cleanup() { kill "$HOST" "$LOGCAT" 2>/dev/null; pkill -f native-host.mjs 2>/dev/null; pkill -f "adb logcat" 2>/dev/null; true; }
trap cleanup EXIT
for i in $(seq 1 30); do curl -sf http://127.0.0.1:8765/ping >/dev/null && break; sleep 1; done

cd app
timeout 35m flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/android_test.dart -d emulator-5554 \
  --dart-define=DATA_SOURCE=static \
  --dart-define=STATIC_BASE=https://solotube-preview.web.app/data \
  --dart-define=SIGNIN_PREVIEW=true 2>&1 | tee "$OUT/drive.log" | grep -avE '^[VDW]/|^I/[^f]'
# (the device's own log lines are kept in drive.log and logcat.txt, not printed)
DRIVE=${PIPESTATUS[0]}
cd ..

echo "================ VERDICT ================"
echo "flutter drive exit code: $DRIVE"
WALK=0
if grep -ahE "STEP FAILED|FAILED STEPS" "$OUT/drive.log" | grep -v "PLAYER STEP" | grep -v "BLOCKED" | head -40 | grep .; then WALK=1; echo "the screen walkthrough (screens_test.dart) had failed steps (above)"; fi
curl -s -o "$OUT/summary.txt" -w "%{http_code}" http://127.0.0.1:8765/summary > "$OUT/summary.code"
cat "$OUT/summary.txt"
cleanup
SUM=$(cat "$OUT/summary.code")
if [ "$WALK" != 0 ] && grep -q "YOUTUBE BOT CHECK" "$OUT/summary.txt"; then echo "NOTE: YouTube refused playback on this runner; the walkthrough steps that need a playing video (subtitle words, fullscreen subtitles) cannot pass here, and later steps can fail in their wake."; fi
if [ "$DRIVE" != 0 ] || [ "$WALK" != 0 ] || [ "$SUM" != 200 ]; then echo "ANDROID NATIVE: FAILED"; exit 1; fi
echo "ANDROID NATIVE: PASSED"
