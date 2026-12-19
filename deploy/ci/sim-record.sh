#!/bin/bash
# Screen recording of an iOS Simulator for the owner (Quoc, 2026-12-19).
#   sim-record.sh start <udid>      start recording in the background
#   sim-record.sh stop  <out.mp4>   stop and write a phone-sized mp4 (if anything was recorded)
# simctl recordVideo is tried first; if it exits at once, a screenshot every 2 s
# is taken instead and turned into a video. Never fails the calling step.
set -u
dir=/tmp/sim-record
case "${1:-}" in
  start)
    udid=$2
    rm -rf "$dir"; mkdir -p "$dir/frames"
    xcrun simctl io "$udid" recordVideo --codec=h264 --force "$dir/raw.mp4" >"$dir/rec.log" 2>&1 &
    echo $! >"$dir/rec.pid"
    sleep 5
    if ! kill -0 "$(cat "$dir/rec.pid")" 2>/dev/null; then
      echo "recordVideo stopped at once:"; cat "$dir/rec.log"
      ( i=0; while [ ! -f "$dir/stop" ]; do
          i=$((i + 1)); perl -e 'alarm shift; exec @ARGV' 20 xcrun simctl io "$udid" screenshot --type=jpeg \
            "$dir/frames/$(printf %05d $i).jpg" >/dev/null 2>&1 || true
          sleep 2
        done ) &
      echo $! >"$dir/loop.pid"
      echo "recording by screenshots every 2 s instead"
    else
      echo "recording the simulator screen"
    fi
    ;;
  stop)
    out=$2
    touch "$dir/stop"
    if [ -f "$dir/rec.pid" ]; then
      pid=$(cat "$dir/rec.pid"); kill -INT "$pid" 2>/dev/null || true
      for _ in $(seq 1 60); do kill -0 "$pid" 2>/dev/null || break; sleep 1; done
    fi
    [ -f "$dir/loop.pid" ] && { for _ in $(seq 1 30); do kill -0 "$(cat "$dir/loop.pid")" 2>/dev/null || break; sleep 1; done; }
    echo "recorder log:"; cat "$dir/rec.log" 2>/dev/null | tail -5
    ls -la "$dir/raw.mp4" 2>/dev/null
    mkdir -p "$(dirname "$out")"
    command -v ffmpeg >/dev/null || HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 \
      perl -e 'alarm shift; exec @ARGV' 400 brew install ffmpeg >/dev/null 2>&1 || true
    vf="scale=-2:'min(960,ih)':force_divisible_by=2,format=yuv420p"
    if [ -s "$dir/raw.mp4" ]; then
      perl -e 'alarm shift; exec @ARGV' 600 ffmpeg -loglevel error -y -i "$dir/raw.mp4" -vf "$vf" -r 15 \
        -c:v libx264 -crf 30 -preset veryfast -an "$out" || cp "$dir/raw.mp4" "$out"
    elif ls "$dir"/frames/*.jpg >/dev/null 2>&1; then
      # 2 s between frames, shown at 2x speed.
      perl -e 'alarm shift; exec @ARGV' 600 ffmpeg -loglevel error -y -framerate 1 -pattern_type glob -i "$dir/frames/*.jpg" \
        -vf "$vf" -r 10 -c:v libx264 -crf 28 -preset veryfast "$out" || true
    fi
    ls -la "$out" 2>/dev/null || echo "no recording"
    ;;
esac
exit 0
