---
name: run-arnuo
description: Build, launch, and drive the Arnuo app (Debug build) on this Mac. Use when asked to run or start Arnuo, open an image in it, take a screenshot of its window, check animated GIF playback, or measure its CPU, memory, or main-thread load.
---

Arnuo is a macOS app, so it runs right here (no VM). Drive it with
`.claude/skills/run-arnuo/driver.sh`: it builds the app, starts its own instance, opens files in it,
screenshots its window and measures it. Paths are relative to the repo root.

## Run (agent path)

```bash
D=.claude/skills/run-arnuo/driver.sh
R=$($D dir)                                # this checkout's run folder: build, GIFs, screenshots

$D build                                   # Debug build into $R/dd (about 10 s incremental)
$D gifs                                    # test GIFs into $R/gifs (see below)
$D launch "$R/gifs/1-infinite-loop.gif"    # new instance; prints its pid
$D ss "$R/a.png" 600                       # window screenshot + a 600 px copy, a-small.png: Read that one
$D open "$R/gifs/7-large-4000x3000.gif"    # show another file in the same window
$D stats                                   # cpu %, rss, and the real footprint
$D busy 2                                  # main thread busy N of M samples, plus the threads that ran
$D quit                                    # stops only the instance launch started
```

Run `$D` with no arguments for the list of commands. Read the `-small.png`
copy: full window shots are about 2400×1700 and waste context.

To check that an animation advances, take two `ss` shots a moment apart and
compare the frame numbers drawn on the test GIFs.

To check that a GIF keeps looping past its own loop count, wait until one play
would be over before the first shot. One play of `2-loopcount-2` takes 6 s
(ImageIO reads it as 3 plays of 2 s), and one play of `3-no-loop-block` takes
2 s. Shots taken sooner pass even if Arnuo obeyed the count:

```bash
$D launch "$R/gifs/2-loopcount-2.gif"; $D wait 7
$D ss "$R/a.png" 600; $D wait 0.5; $D ss "$R/b.png" 600   # frame numbers must differ
```

### Test GIFs (`$D gifs`, from `makegifs.swift`)

Each frame shows "frame / count   delay ms", a white bar that moves one step per
frame, and eight pure sRGB patches (to spot color shifts). `6-transparent` is
the exception: an orange circle that moves on a transparent background, with a
black label. SPEC: every GIF
loops forever whatever its loop count; frames under 0.02 s show for 0.1 s.

The patches are exact 255/0 values in the files. An `ss` screenshot is in the
display's color space, so on a wide-gamut display they read as other values;
compare against a screenshot of a known-good build,
not against 255/0. `$D gifs` takes about 6 s and about 270 MB: the large GIF is
encoded one frame at a time (ImageIO would hold all 60 frames, about 8 GB).

| File | What it checks |
|---|---|
| 1-infinite-loop | 20 × 100 ms, plain loop |
| 2-loopcount-2 / 3-no-loop-block | must still loop forever |
| 4-uneven-delays | 20 ms to 2 s per frame |
| 5-zero-delay | 0 ms → about 2 s per cycle |
| 6-transparent | no trails from earlier frames |
| 7-large-4000x3000 | 60 × 40 ms; decode load (the decoder thread runs in nearly every `busy` sample, main thread idle) |

## Run (human path)

Open `Arnuo.xcodeproj` in Xcode and run the scheme Arnuo.

## Test

```bash
xcodebuild test -project Arnuo.xcodeproj -scheme Arnuo -destination 'platform=macOS'
```

## Gotchas

- **`key` needs Accessibility.** `$D key right` sends keys through System
  Events. Without Accessibility permission for the terminal, it fails with
  `osascriptにはキー操作の送信は許可されません。 (1002)` ("osascript is not
  allowed to send keystrokes"). To grant it: System Settings › Privacy & Security
  › Accessibility. Where it isn't granted, use `$D open <file>` to move between
  images instead.
- **`key` sends nothing unless Arnuo is in front.** System Events types into
  whatever app is frontmost, so `key` brings Arnuo forward, waits up to 2 s for it,
  and otherwise fails with "Arnuo did not come to the front; no key was sent".
  It accepts only the key names in `driver.sh`'s usage or a single character, and
  only the modifiers `command`, `option`, `shift` and `control` (for example
  `$D key right` or `$D key delete command`). Anything else is an error, so
  nothing is typed letter by letter.
- **`ss`, `stats` and `busy` bring Arnuo to the front first.** Arnuo pauses
  animation while its window is covered (SPEC §5.3), and `screencapture -l` still
  captures a covered window, so a shot or a measurement could show playback
  stopped when it isn't. If Arnuo doesn't come forward within 2 s, they fail with
  "Arnuo did not come to the front". Keep its window on the current Space and
  don't cover it while a check runs.
- **`ss` needs Screen Recording** permission for the terminal (System Settings ›
  Privacy & Security › Screen Recording).
- **The driver's build has its own bundle id** (`jp.sprout2000.Arnuo.run-arnuo`,
  set on the xcodebuild command line), so the files it opens stay out of the user's
  Open Recent list, and its settings and window frame are its own.
- **One run folder per checkout.** `$D dir` is under `$TMPDIR`, named from a hash
  of the repo path, so worktrees and clones don't share a build or pid file. Two
  sessions in the *same* checkout do share them: give each its own `ARNUO_RUN`.
- **CPU % in `stats` is `ps`'s decaying average,** so it lags for a few seconds
  after `open`. For load, prefer `busy`.
- **RSS is misleading.** While the 4000×3000 GIF plays, `ps` reports 1.2–1.8 GB,
  but the footprint is about 300 MB. The rest is freed large mallocs that the OS
  can reclaim. Go by the `Footprint` line.
- **Run `busy` a second or more after `open`.** Right after opening, the main
  thread lays out the window (`NSWindowResizing`), which counts as busy.
- **How `busy` counts** (`busy.awk`). The main thread is idle only while its run
  loop waits for events; a synchronous XPC or WindowServer call counts as busy,
  even though it also waits in `mach_msg2_trap`. The thread list counts only
  samples in which a thread ran, not those it spent blocked (condition waits,
  Mach messages, parked workqueue threads). It merges a thread that ran on
  several queues, such as the decoder thread, which also shows up as
  `com.apple.root.user-initiated-qos` while ImageIO decodes in parallel.
  `busy` takes whole seconds only.
- **The driver tracks one instance.** `launch` always starts a new instance
  (`open -n`), but first stops the one an earlier `launch` started, so you can
  rebuild and launch again without `quit`. Other instances (the user's, or ones
  started outside the driver) are left alone; `launch` lists any of this build in a
  `note:` line. It finds its instance by comparing executable paths, so `//`,
  symlinks and characters such as `+ ( [` in `ARNUO_RUN` are fine.
- **`open` goes to the driver's instance by pid.** `open -a <app>` would hand the
  file to the *oldest* instance running from that path; the driver sends the
  open-documents event to its own pid instead (helper `$R/opendoc`).
- **`quit` stops only the pid in `$R/pid`** and waits for it to exit. That file also
  records the start time; the driver trusts it only while that pid still runs
  `$R/dd/.../Arnuo` and started then, so a pid reused by another app is never
  touched, and a stale file is removed.
- **`build` goes by xcodebuild's exit status**, not by whether `Arnuo.app` exists,
  so a failed build never passes for the bundle an earlier build left. The full
  log is in `$R/build.log`.
- Use `ss`, not a full-screen capture. `ss` uses `screencapture -l <window id>`,
  which only needs the window id. The driver compiles a small helper,
  `$R/winid`, to look the id up. Helpers are rebuilt when their source in
  `driver.sh` changes, and a compile error stops the command.

## Troubleshooting

- `launch failed` → check that `$R/dd/Build/Products/Debug/Arnuo.app` exists
  (`$D build`). If an instance appeared anyway, `$D launch` lists it in a `note:`
  line next time; stop it by that pid.
- `not running (use launch)` → the instance was closed or quit; launch it again.
