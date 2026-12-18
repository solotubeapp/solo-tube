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
for f in solotube-batch ffmpeg; do
  lipo -archs "$DATA/bin/$f" 2>/dev/null | grep -qw "$(uname -m)" || { echo "$f is not built for $(uname -m)"; exit 1; }
done
"$DATA/bin/ffmpeg" -hide_banner -version | head -1
if [ -n "$CSV" ] && ! [ "$CSV" -ef "$DATA/channels.csv" ]; then
  cp "$CSV" "$DATA/channels.csv"
fi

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

# yt-dlp needs a JS runtime (deno) for YouTube; put its folder on launchd's PATH.
EXTRA=""
for d in "$HOME/.deno/bin" "$HOME/.local/bin" /opt/homebrew/bin /usr/local/bin; do
  [ -x "$d/deno" ] && { EXTRA="$d"; break; }
done
RUNPATH="$DATA/bin:$HOME/.local/bin${EXTRA:+:$EXTRA}:/usr/bin:/bin:/usr/sbin:/sbin"
PATH="$RUNPATH" "$HOME/.local/bin/yt-dlp" --version >/dev/null || { echo "yt-dlp does not run with launchd's PATH"; exit 1; }

sed -e "s#__HOME__#$HOME#g" -e "s#__PATH__#$RUNPATH#g" "$HERE/com.solotube.batch.plist" > "$PLIST.new"
plutil -lint "$PLIST.new" >/dev/null
mv -f "$PLIST.new" "$PLIST"
SVC="gui/$(id -u)/com.solotube.batch"
if launchctl print "$SVC" >/dev/null 2>&1; then
  launchctl bootout "$SVC" 2>/dev/null || true
  for _ in $(seq 1 30); do launchctl print "$SVC" >/dev/null 2>&1 || break; sleep 1; done
fi
launchctl enable "$SVC" 2>/dev/null || true
for i in 1 2 3 4 5; do
  launchctl bootstrap "gui/$(id -u)" "$PLIST" && break
  [ "$i" = 5 ] && { echo "launchctl bootstrap failed"; exit 1; }
  sleep 2
done
launchctl print "$SVC" | grep -E 'state|run interval|last exit' || true
echo "installed; status: $DATA/bin/solotube-batch status -data $DATA"
