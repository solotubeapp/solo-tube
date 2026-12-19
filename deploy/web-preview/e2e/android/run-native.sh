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
(cd "$E2E" && OUT="$OUT" node native-host.mjs 2>&1 | sed -u 's/^/[host] /' | tee "$OUT/host.log") &
for i in $(seq 1 30); do curl -sf http://127.0.0.1:8765/ping >/dev/null && break; sleep 1; done

cd app
timeout 50m flutter drive --driver=test_driver/integration_test.dart \
  --target=integration_test/android_test.dart -d emulator-5554 \
  --dart-define=DATA_SOURCE=static \
  --dart-define=STATIC_BASE=https://solotube-preview.web.app/data \
  --dart-define=SIGNIN_PREVIEW=true 2>&1 | tee "$OUT/drive.log"
DRIVE=${PIPESTATUS[0]}
cd ..

echo "================ VERDICT ================"
echo "flutter drive exit code: $DRIVE"
WALK=0
if grep -aE "STEP FAILED|FAILED STEPS" "$OUT/logcat.txt" "$OUT/drive.log" | head -40; then WALK=1; echo "the screen walkthrough (screens_test.dart) had failed steps (above)"; fi
curl -s -o "$OUT/summary.txt" -w "%{http_code}" http://127.0.0.1:8765/summary > "$OUT/summary.code"
cat "$OUT/summary.txt"
SUM=$(cat "$OUT/summary.code")
if [ "$DRIVE" != 0 ] || [ "$WALK" != 0 ] || [ "$SUM" != 200 ]; then echo "ANDROID NATIVE: FAILED"; exit 1; fi
echo "ANDROID NATIVE: PASSED"
