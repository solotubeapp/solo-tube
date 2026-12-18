#!/bin/bash
# Installs the hourly subtitle run on the home Mac.
#
#   deploy/mac/install-batch.sh SRC_DIR [ENV_FILE] [CHANNELS_CSV]
#
# SRC_DIR holds solotube-batch (GOOS=darwin GOARCH=arm64 go build ./cmd/batch) and ffmpeg.
# ENV_FILE (optional) is copied to ~/SoloTubeData/.env with mode 600; only the keys the
# batch needs are kept. CHANNELS_CSV (optional) runs `batch select` when no queue exists.
# Data lives in ~/SoloTubeData, outside Documents/Desktop, so launchd needs no extra
# privacy permission. Safe to run again (upgrades the binaries, keeps data).
set -euo pipefail
SRC=${1:?usage: install-batch.sh SRC_DIR [ENV_FILE] [CHANNELS_CSV]}
ENV_FILE=${2:-}
CSV=${3:-}
DATA="$HOME/SoloTubeData"
PLIST="$HOME/Library/LaunchAgents/com.solotube.batch.plist"
HERE="$(cd "$(dirname "$0")" && pwd)"

mkdir -p "$DATA/bin" "$DATA/logs"
for f in solotube-batch ffmpeg; do
  install -m 755 "$SRC/$f" "$DATA/bin/$f.new"
  xattr -d com.apple.quarantine "$DATA/bin/$f.new" 2>/dev/null || true
  codesign --verify "$DATA/bin/$f.new" 2>/dev/null || codesign -s - -f "$DATA/bin/$f.new"
  mv -f "$DATA/bin/$f.new" "$DATA/bin/$f"
done
"$DATA/bin/ffmpeg" -hide_banner -version | head -1
[ -n "$CSV" ] && cp "$CSV" "$DATA/channels.csv"

if [ -n "$ENV_FILE" ]; then
  umask 077
  grep -E '^(export )?(GROQ_API_KEY|GEMINI_API_KEY|YOUTUBE_API_KEY)=' "$ENV_FILE" > "$DATA/.env.new"
  mv -f "$DATA/.env.new" "$DATA/.env"
  chmod 600 "$DATA/.env"
fi
[ -f "$DATA/.env" ] || { echo "missing $DATA/.env"; exit 1; }

if [ ! -f "$DATA/queue.json" ] && [ -f "$DATA/channels.csv" ]; then
  "$DATA/bin/solotube-batch" select -data "$DATA" -csv "$DATA/channels.csv"
fi

sed "s#__HOME__#$HOME#g" "$HERE/com.solotube.batch.plist" > "$PLIST.new"
plutil -lint "$PLIST.new" >/dev/null
mv -f "$PLIST.new" "$PLIST"
launchctl bootout "gui/$(id -u)/com.solotube.batch" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"
launchctl print "gui/$(id -u)/com.solotube.batch" | grep -E 'state|run interval|last exit' || true
echo "installed; status: $DATA/bin/solotube-batch status -data $DATA"
