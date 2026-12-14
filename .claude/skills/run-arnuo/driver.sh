#!/bin/bash
# Drives a Debug build of Arnuo for agents: build, launch, open files, press keys, screenshot, measure, quit.
# Usage: driver.sh <command> [args]   (run from anywhere; paths are resolved from the repo)
#   build                 Debug build into $ARNUO_RUN/dd (quiet; prints errors only)
#   launch [file...]      start a new instance of the built app (optionally opening files); remembers its pid
#   open <file>           show a file in the running instance (the same window)
#   key <name|char> [mods]  press a key in Arnuo: left right up down space return escape delete, or one character;
#                         mods: comma list of command,option,shift,control (needs Accessibility for the terminal)
#   ss <out.png> [maxpx]  screenshot the Arnuo window (no shadow); with maxpx, also writes <out>-small.png
#   stats                 CPU %, RSS and the real footprint (RSS overstates: freed large mallocs stay resident)
#   busy [secs]           sample for secs (default 3): how much of the time the main thread was not idle
#   gifs [dir]            write the test GIFs (default $ARNUO_RUN/gifs)
#   quit                  stop the instance this driver launched
set -euo pipefail
REPO=$(cd "$(dirname "$0")/../../.." && pwd)
SKILL="$REPO/.claude/skills/run-arnuo"
T=${TMPDIR:-/tmp}; ARNUO_RUN=${ARNUO_RUN:-${T%/}/arnuo-run}   # $TMPDIR ends in "/"; a "//" would break pgrep -f
APP="$ARNUO_RUN/dd/Build/Products/Debug/Arnuo.app"
PIDFILE="$ARNUO_RUN/pid"
mkdir -p "$ARNUO_RUN"

wait_s() { perl -e "select(undef,undef,undef,$1)"; }   # foreground `sleep` is blocked in some agent shells
pid() { [ -f "$PIDFILE" ] && kill -0 "$(cat "$PIDFILE")" 2>/dev/null && cat "$PIDFILE" || { echo "not running (use launch)" >&2; exit 1; }; }

# Window id of the pid's main (layer 0) on-screen window, for screencapture -l.
winid() {
  local bin="$ARNUO_RUN/winid"
  if [ ! -x "$bin" ]; then
    cat > "$ARNUO_RUN/winid.swift" <<'E'
import CoreGraphics
let pid = Int(CommandLine.arguments[1])!
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
for w in list where (w[kCGWindowOwnerPID as String] as? Int) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
    print(w[kCGWindowNumber as String]!); break
}
E
    swiftc -O "$ARNUO_RUN/winid.swift" -o "$bin" 2>/dev/null
  fi
  "$bin" "$1"
}

cmd=${1:-}; shift || true
case "$cmd" in
build)
  xcodebuild build -project "$REPO/Arnuo.xcodeproj" -scheme Arnuo -destination 'platform=macOS' \
    -derivedDataPath "$ARNUO_RUN/dd" -quiet 2>&1 | grep -E "error|warning: .*Arnuo/" || true
  [ -d "$APP" ] && echo "built $APP" || { echo "build failed" >&2; exit 1; } ;;
launch)
  [ -d "$APP" ] || { echo "no build; run: driver.sh build" >&2; exit 1; }
  before=$(pgrep -f "$APP/Contents/MacOS/Arnuo" || true)
  open -n -a "$APP" "$@"
  for _ in $(seq 1 40); do
    p=$(pgrep -f "$APP/Contents/MacOS/Arnuo" | grep -vxF "${before:-none}" | head -1 || true)
    [ -n "$p" ] && [ -n "$(winid "$p")" ] && break; wait_s 0.25
  done
  [ -n "${p:-}" ] || { echo "launch failed" >&2; exit 1; }
  echo "$p" > "$PIDFILE"; wait_s 0.5; echo "pid $p" ;;
open)
  pid >/dev/null; open -a "$APP" "$1"; wait_s 1 ;;
key)
  p=$(pid); k=$1; mods=${2:-}
  case "$k" in
    left) code=123;; right) code=124;; down) code=125;; up) code=126;; space) code=49;;
    return) code=36;; escape) code=53;; delete) code=51;; *) code="";;
  esac
  using=""; [ -n "$mods" ] && using=" using {$(echo "$mods" | sed 's/\([a-z]*\)/\1 down/g')}"
  if [ -n "$code" ]; then press="key code $code$using"; else press="keystroke \"$k\"$using"; fi
  osascript -e "tell application \"System Events\" to set frontmost of (first process whose unix id is $p) to true" \
            -e "delay 0.2" -e "tell application \"System Events\" to $press"
  wait_s 0.3 ;;
ss)
  p=$(pid); w=$(winid "$p"); [ -n "$w" ] || { echo "no window on screen" >&2; exit 1; }
  screencapture -x -o -l "$w" "$1"
  if [ -n "${2:-}" ]; then sips -Z "$2" "$1" --out "${1%.png}-small.png" >/dev/null; echo "${1%.png}-small.png"; else echo "$1"; fi ;;
stats)
  p=$(pid); ps -o %cpu=,rss= -p "$p" | awk '{printf "cpu %s%%  rss %.0f MB\n", $1, $2/1024}'
  footprint "$p" 2>/dev/null | grep -m1 Footprint ;;
busy)
  p=$(pid); out="$ARNUO_RUN/sample.txt"; sample "$p" "${1:-3}" -file "$out" >/dev/null 2>&1
  # Main thread block: from its header to the next thread header; idle = waiting in mach_msg2_trap.
  awk '/com.apple.main-thread/{f=1; total=$1; next} f && /^    [0-9]+ Thread_/{f=0} f && /mach_msg2_trap/{gsub(/[^0-9 ]/," "); split($0,a," "); idle+=a[1]} END{printf "main thread idle %d of %d samples\n", idle, total}' "$out"
  grep -E "^    [0-9]+ Thread_.*DispatchQueue" "$out" | sort -rn | head -6 | cut -c1-120 ;;
gifs)
  swift "$SKILL/makegifs.swift" "${1:-$ARNUO_RUN/gifs}" ;;
quit)
  if [ -f "$PIDFILE" ]; then kill "$(cat "$PIDFILE")" 2>/dev/null || true; rm -f "$PIDFILE"; fi; echo stopped ;;
*)
  sed -n '2,15p' "$0"; exit 1 ;;
esac
