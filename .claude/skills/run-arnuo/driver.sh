#!/bin/bash
# Drives a Debug build of Arnuo for agents: build, launch, open files, press keys, screenshot, measure, quit.
# Usage: driver.sh <command> [args]   (run from anywhere; paths are resolved from the repo)
#   dir                   print the run folder ($ARNUO_RUN): build, pid, GIFs, logs
#   build                 Debug build into $ARNUO_RUN/dd (quiet; prints errors only; full log in build.log),
#                         with its own bundle id so the user's Arnuo keeps its recents and settings
#   launch [file...]      start a new instance of the built app (optionally opening files); remembers its pid
#                         and first stops the instance an earlier launch started
#   open <file...>        show files in that instance (the same window), even if other instances run
#   key <name|char> [mods]  press a key in Arnuo: a name (left right up down space return enter tab escape delete
#                         forwarddelete home end pageup pagedown) or one character; mods: comma list of
#                         command,option,shift,control. Needs Accessibility for the terminal; sends nothing
#                         unless Arnuo is frontmost
#   ss <out.png> [maxpx]  screenshot the Arnuo window (no shadow); with maxpx, also writes <out>-small.png
#   stats                 CPU %, RSS and the real footprint (RSS overstates: freed large mallocs stay resident)
#                         (ss, stats and busy first bring Arnuo to the front: covered, it pauses animation)
#   wait <secs>           wait (foreground `sleep` is blocked in some agent shells)
#   busy [secs]           sample for whole secs (default 3): main-thread busy samples, and the threads that ran
#   gifs [dir]            write the test GIFs (default $ARNUO_RUN/gifs)
#   quit                  stop the instance this driver launched
set -euo pipefail
unset CDPATH   # an exported CDPATH makes `cd` print the path, which would end up inside $REPO
REPO=$(cd "$(dirname "$0")/../../.." && pwd)
SKILL="$REPO/.claude/skills/run-arnuo"
# One run folder per checkout, so sessions in other worktrees or clones don't replace each other's build
# and pid file. ($TMPDIR is per user and ends in "/"; strip it for tidy paths.)
T=${TMPDIR:-/tmp}; ARNUO_RUN=${ARNUO_RUN:-${T%/}/arnuo-run-$(printf %s "$REPO" | shasum | cut -c1-8)}
# The driver's build gets its own bundle id: with the app's own, every file it opened went into the user's
# Open Recent list, and it shared the user's settings and saved window frame.
BUNDLE_ID=jp.sprout2000.Arnuo.run-arnuo
APP="$ARNUO_RUN/dd/Build/Products/Debug/Arnuo.app"
PIDFILE="$ARNUO_RUN/pid"
mkdir -p "$ARNUO_RUN"

wait_s() { perl -e "select(undef,undef,undef,$1)"; }   # foreground `sleep` is blocked in some agent shells
# Canonical path of a file (resolves /var -> /private/var and doubled slashes), for comparing executables.
canon() { (cd "$(dirname "$1")" 2>/dev/null && echo "$(pwd -P)/$(basename "$1")"); }
EXE=$(canon "$APP/Contents/MacOS/Arnuo" || echo "$APP/Contents/MacOS/Arnuo")
# The pid file holds the pid and its start time. It outlives the app (Arnuo quits when its last window
# closes, on ⌘Q or on a crash) and pids are reused, so a live pid alone could be any other process:
# only trust it while the process still runs this build's executable and started at the recorded time.
# Start time in one fixed form: ps pads it with spaces and localizes it, and `read` would trim the padding.
started() { LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null | awk '{$1=$1; print}'; }
is_ours() { local c; c=$(ps -o comm= -p "$1" 2>/dev/null) && [ -n "$c" ] && [ "$(canon "$c")" = "$EXE" ]; }
# Pids of every running instance of this build. Executables are compared as canonical paths, not as a
# pgrep pattern, so "//", symlinks and characters such as + ( [ in the run folder don't hide one.
instances() {
  ps -axo pid=,comm= | while read -r p c; do
    case "$c" in */Contents/MacOS/Arnuo) if [ "$(canon "$c")" = "$EXE" ]; then echo "$p"; fi ;; esac
  done
}
# Waits up to 5 s for a pid to exit, so the next launch doesn't overlap a dying instance.
wait_gone() { for _ in $(seq 1 50); do kill -0 "$1" 2>/dev/null || return 0; wait_s 0.1; done; }
pid() {
  local p="" s=""
  if [ -f "$PIDFILE" ]; then
    { read -r p; read -r s; } < "$PIDFILE" || true
    if [ -n "$p" ] && is_ours "$p" && [ "$(started "$p")" = "$s" ]; then echo "$p"; return; fi
    rm -f "$PIDFILE"   # stale: the instance is gone, or its pid now belongs to another process
  fi
  echo "not running (use launch)" >&2; exit 1
}

# Small Swift helpers, compiled into $ARNUO_RUN on first use and again whenever their source here changes.
# Call `helper <name>` as a plain command first: a compile error then shows and stops the driver.
helper() {
  local src="$ARNUO_RUN/$1.swift" bin="$ARNUO_RUN/$1" new
  new=$("$1_src")
  if [ ! -x "$bin" ] || [ "$(cat "$src" 2>/dev/null)" != "$new" ]; then
    printf '%s\n' "$new" > "$src"
    swiftc -O "$src" -o "$bin" >&2 || { rm -f "$bin"; echo "could not compile $src" >&2; exit 1; }
  fi
}
# Window id of the pid's main (layer 0) on-screen window, for screencapture -l.
winid_src() { cat <<'E'
import CoreGraphics
let pid = Int(CommandLine.arguments[1])!
let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as! [[String: Any]]
for w in list where (w[kCGWindowOwnerPID as String] as? Int) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
    print(w[kCGWindowNumber as String]!); break
}
E
}
winid() { "$ARNUO_RUN/winid" "$1"; }
# Brings a pid to the front and waits until it is frontmost. Arnuo pauses animation while its window is
# covered (SPEC §5.3), so a screenshot or a measurement of a covered window would show it stopped.
front_src() { cat <<'E'
import AppKit
let pid = pid_t(CommandLine.arguments[1])!
guard let app = NSRunningApplication(processIdentifier: pid) else { exit(1) }
app.activate()
for _ in 0..<40 {
    if NSWorkspace.shared.frontmostApplication?.processIdentifier == pid { exit(0) }
    RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.05))
}
FileHandle.standardError.write("Arnuo did not come to the front; a covered window pauses animation\n".data(using: .utf8)!)
exit(1)
E
}
front() { helper front; "$ARNUO_RUN/front" "$1"; wait_s 0.3; }
# Sends the open-documents Apple event to one pid and brings it to the front. `open -a <app>` can't pick
# the instance: LaunchServices hands the files to the oldest one running from that path.
opendoc_src() { cat <<'E'
import AppKit
let args = CommandLine.arguments
let pid = pid_t(args[1])!
let files = NSAppleEventDescriptor.list()
for (i, path) in args.dropFirst(2).enumerated() {
    files.insert(NSAppleEventDescriptor(fileURL: URL(fileURLWithPath: path).standardizedFileURL), at: i + 1)
}
let event = NSAppleEventDescriptor(eventClass: AEEventClass(kCoreEventClass), eventID: AEEventID(kAEOpenDocuments),
                                   targetDescriptor: NSAppleEventDescriptor(processIdentifier: pid),
                                   returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
event.setParam(files, forKeyword: keyDirectObject)
do { _ = try event.sendEvent(options: [.waitForReply], timeout: 10) } catch {
    FileHandle.standardError.write("open failed: \(error)\n".data(using: .utf8)!); exit(1)
}
NSRunningApplication(processIdentifier: pid)?.activate()
E
}

cmd=${1:-}; shift || true
case "$cmd" in
build)
  # Judge by xcodebuild's own status: a bundle left by an earlier build would otherwise pass for this one.
  log="$ARNUO_RUN/build.log"; status=0
  xcodebuild build -project "$REPO/Arnuo.xcodeproj" -scheme Arnuo -destination 'platform=macOS' \
    -derivedDataPath "$ARNUO_RUN/dd" PRODUCT_BUNDLE_IDENTIFIER="$BUNDLE_ID" -quiet > "$log" 2>&1 || status=$?
  grep -E "error|warning: .*Arnuo/" "$log" || { [ "$status" -eq 0 ] || tail -20 "$log"; }
  [ "$status" -eq 0 ] || { echo "build failed (xcodebuild exit $status; full log: $log)" >&2; exit 1; }
  [ -d "$APP" ] || { echo "build failed: no $APP" >&2; exit 1; }
  echo "built $APP" ;;
launch)
  [ -d "$APP" ] || { echo "no build; run: driver.sh build" >&2; exit 1; }
  helper winid
  # Stop the instance an earlier launch started: left running, it would keep the old code and its load.
  if old=$(pid 2>/dev/null); then kill "$old" 2>/dev/null || true; wait_gone "$old"; echo "stopped $old"; fi
  rm -f "$PIDFILE"
  before=$(instances)
  open -n -a "$APP" "$@"
  p=""
  for _ in $(seq 1 40); do
    p=$(instances | grep -vxF "${before:-none}" | head -1 || true)
    [ -n "$p" ] && [ -n "$(winid "$p")" ] && break; wait_s 0.25
  done
  [ -n "$p" ] || { echo "launch failed: no new instance of $APP" >&2; exit 1; }
  { echo "$p"; started "$p"; } > "$PIDFILE"; wait_s 0.5; echo "pid $p"
  others=$(instances | grep -vxF "$p" | tr '\n' ' ' || true)
  [ -z "$others" ] || echo "note: other instances of this build are running (not the driver's): $others" >&2 ;;
open)
  [ $# -gt 0 ] || { echo "usage: driver.sh open <file...>" >&2; exit 1; }
  p=$(pid); helper opendoc; "$ARNUO_RUN/opendoc" "$p" "$@"; wait_s 1 ;;
key)
  [ $# -ge 1 ] || { echo "usage: driver.sh key <name|char> [mods]" >&2; exit 1; }
  k=$1; mods=${2:-}
  # Check everything before touching the app: an unknown name used to be typed letter by letter
  # ("home" pressed h, o, m, e: Arnuo shortcuts), and stray modifiers broke the AppleScript.
  case "$k" in
    left) code=123;; right) code=124;; down) code=125;; up) code=126;; space) code=49;;
    return) code=36;; enter) code=76;; tab) code=48;; escape) code=53;; delete) code=51;;
    forwarddelete) code=117;; home) code=115;; end) code=119;; pageup) code=116;; pagedown) code=121;;
    *) code=""
       [ "${#k}" -eq 1 ] || { echo "unknown key '$k': use a key name or one character" >&2; exit 1; } ;;
  esac
  using=""
  if [ -n "$mods" ]; then
    list=""
    for m in $(echo "$mods" | tr ',' ' '); do
      case "$m" in command|option|shift|control) list="${list:+$list, }$m down" ;;
        *) echo "unknown modifier '$m': use command, option, shift or control" >&2; exit 1 ;; esac
    done
    using=" using {$list}"
  fi
  if [ -n "$code" ]; then press="key code $code$using"
  else e=${k//\\/\\\\}; e=${e//\"/\\\"}; press="keystroke \"$e\"$using"; fi
  p=$(pid)
  # Send only once Arnuo is frontmost: System Events types into whatever app is in front, so a
  # keystroke such as ⌘Q or ⌘⌫ would otherwise reach the terminal or Finder.
  osascript -e 'tell application "System Events"' \
            -e "set proc to first process whose unix id is $p" -e 'set frontmost of proc to true' \
            -e 'repeat 40 times' -e 'if frontmost of proc then exit repeat' -e 'delay 0.05' -e 'end repeat' \
            -e 'if not (frontmost of proc) then error "Arnuo did not come to the front; no key was sent" number 1' \
            -e "$press" -e 'end tell'
  wait_s 0.3 ;;
ss)
  p=$(pid); helper winid; front "$p"; w=$(winid "$p"); [ -n "$w" ] || { echo "no window on screen" >&2; exit 1; }
  screencapture -x -o -l "$w" "$1"
  if [ -n "${2:-}" ]; then sips -Z "$2" "$1" --out "${1%.png}-small.png" >/dev/null; echo "${1%.png}-small.png"; else echo "$1"; fi ;;
stats)
  p=$(pid); front "$p"; ps -o %cpu=,rss= -p "$p" | awk '{printf "cpu %s%%  rss %.0f MB\n", $1, $2/1024}'
  fp=$(footprint "$p" 2>&1) || { echo "footprint failed: $fp" >&2; exit 1; }
  echo "$fp" | grep -m1 Footprint ;;
busy)
  secs=${1:-3}
  # sample takes whole seconds: "0.5" or "abc" would quietly take one sample, and "-1" fails.
  [[ "$secs" =~ ^[1-9][0-9]*$ ]] || { echo "busy takes whole seconds (1 or more), not '$secs'" >&2; exit 1; }
  p=$(pid); front "$p"; out="$ARNUO_RUN/sample.txt"; rm -f "$out"
  msg=$(sample "$p" "$secs" -file "$out" 2>&1) && [ -s "$out" ] || { echo "sample failed: $msg" >&2; exit 1; }
  awk -f "$SKILL/busy.awk" "$out" ;;
dir)
  echo "$ARNUO_RUN" ;;
wait)
  [[ "${1:-}" =~ ^[0-9]+(\.[0-9]+)?$ ]] || { echo "usage: driver.sh wait <secs>" >&2; exit 1; }
  wait_s "$1" ;;
gifs)
  swift "$SKILL/makegifs.swift" "${1:-$ARNUO_RUN/gifs}" ;;
quit)
  # pid() checks the recorded process is still this build's instance, so a reused pid is never killed.
  if p=$(pid 2>/dev/null); then kill "$p" 2>/dev/null || true; wait_gone "$p"; echo "stopped $p"; else echo "not running"; fi
  rm -f "$PIDFILE" ;;
*)
  awk 'NR > 1 && !/^#/ { exit } NR > 1' "$0"; exit 1 ;;
esac
