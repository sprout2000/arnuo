# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

Arnuo is a single-window macOS image viewer and editor (SwiftUI + AppKit, Swift 6, macOS 14+). It has no third-party dependencies: decoding uses ImageIO, editing uses Core Image, and subject masks and text recognition use Vision.

## Workflow
- Work on the `claude` branch, commit and push. I merge PRs on GitHub.
- Commit messages in English, with a prefix like `fix:` / `feat:` in the subject.
- Don't touch code signing or notarization; I handle that in Xcode.

## Build & test
- Test: `xcodebuild test -project Arnuo.xcodeproj -scheme Arnuo -destination 'platform=macOS'`
- Always run the tests before committing.
- Target macOS 14+, Swift 6. Keep `Localizable.xcstrings` (30 languages) in sync with UI text changes.
- Spec lives in `docs/SPEC.md`; update it when behavior changes, and keep its Japanese translation `docs/SPEC.ja.md` in step.

More commands:

```sh
# Build
xcodebuild build -project Arnuo.xcodeproj -scheme Arnuo -destination 'platform=macOS'

# One suite, or one test (Swift Testing names end in "()")
xcodebuild test -project Arnuo.xcodeproj -scheme Arnuo -destination 'platform=macOS' -only-testing:ArnuoTests/NavigationTests
xcodebuild test -project Arnuo.xcodeproj -scheme Arnuo -destination 'platform=macOS' '-only-testing:ArnuoTests/NavigationTests/openListsFolder()'

# Performance tests (skipped unless ARNUO_PERF is set)
TEST_RUNNER_ARNUO_PERF=1 xcodebuild test -project Arnuo.xcodeproj -scheme Arnuo -destination 'platform=macOS' -only-testing:ArnuoTests/PerformanceTests
```

- There is no linter or formatter configured.
- Debug builds exclude x86_64 (`EXCLUDED_ARCHS`). `scripts/release.sh` (tag / archive / zip) makes the release builds for each architecture; the whole release procedure is in `RELEASING.md`.
- Both targets use file-system-synchronized groups, so new `.swift` files in `Arnuo/` or `ArnuoTests/` are picked up without editing `project.pbxproj`.
- `docs/SPEC.md` and `docs/SPEC.ja.md` carry the current version and build. Version bumps change them and `MARKETING_VERSION` / `CURRENT_PROJECT_VERSION` in `project.pbxproj` (build numbers look like `YYYYMMDD.n`). User-visible changes may also need the README.

## Architecture

**`ViewerModel` (`@MainActor`, `ObservableObject`, `ViewerModel.shared`) holds nearly all app state**: the listed `files`, the current `index`, on-screen `rotations`, the comparison selection, the slideshow and the active `editSession`. It is split across extensions by concern: `+Folder` (listing, watching and rereading the folder, and missing images), `+Keyboard`, `+Compare`, `+Editing` and `+Export` (Save As, Resize, Copy, Share, Trash, Open With, desktop picture). Several `didSet` observers cascade. For example, changing `files` prunes the comparison and prepares the share file. Only the model and its extensions write `files`.

**The display is an AppKit view, not SwiftUI.** `CanvasView` (`NSView`) is split by concern: `CanvasView.swift` holds the stored state, loading (with RAW previews and prefetching of neighbors), zoom and pan, drawing and input; `CanvasView+Decoding` has the pure, off-main-actor decoders, and `+Animation`, `+Swipe`, `+Compare` and `+Transition` the rest. Extensions can't hold stored properties, so a concern's state is a small struct declared in its own file (`SwipeState`, `SlideState`) with `fileprivate` members, held by one property in `CanvasView.swift`; only state shared across files is internal. `ImageCanvas` wraps it for SwiftUI. Images are identified by `CanvasView.Source` (URL + modification date + inode). This lets a rename keep the loaded image and its zoom, while an overwrite under the same name triggers a reload.

**Rename/overwrite tracking has one rule: `FileTracker` (`FileTracking.swift`).** Folder rereads, and actions that must find their image again afterwards (Move to Trash, Resize Image), all use it to map earlier URLs to current ones by name + inode. Don't write a separate heuristic for that. The folder is watched with a `DispatchSource` on its descriptor (`watchFolder` → `scheduleRefresh` → `refreshFolder` → `applyFolderListing`). Listing runs off the main actor (`nonisolated static` helpers), and the result is applied on it. `VolumeUnmountWatcher` handles ejects.

**Editing** is non-destructive and always saves a copy. `EditSession` holds `EditSettings` (a plain value type) and re-renders a scaled-down preview on each change. `EditRenderer` is the pure Core Image pipeline, and the same pipeline renders the full-size image on save (the processing order is in SPEC §13.7). `ThumbnailMaker` coalesces the filter/background thumbnail renders. `OriginalFile` keeps a file descriptor open on the source, so the original can still be read at save time if it was renamed, moved or deleted. On volume eject, it copies the file aside and closes the descriptor.

**Concurrency conventions.** UI state is `@MainActor`. Background work receives `Sendable` values (`SendableImage` and `AutoEnhancement` wrap CG/CI types as `@unchecked Sendable`). Timers on the main run loop are made with `makeMainTimer` (`MainTimer.swift`) so their bodies can touch main-actor state. Unit-conversion helpers in `SafeConversion.swift` guard Double→Int casts against crashes.

**Supported formats** are defined in `ViewerModel` (`supportedExtensions`, `alternateExtensions`, `rawExtensions`, `supportedTypes`) and must stay in sync with `Support/Info.plist` (document types) and the README/SPEC format tables.

Code comments and docs are in plain English, and almost every type and member has a `///` comment explaining *why*. Keep that style.

## Tests

- The tests are Swift Testing (`@Suite` / `@Test` / `#expect`), hosted in the app. Most suites are `@MainActor` and build a fresh `ViewerModel()` rather than using `.shared`.
- Use `TemporaryFolder` (`ArnuoTests/TestSupport.swift`) for real files on disk. Call `folder.closesBeforeRemoval(model)` so the folder watcher doesn't fire while cleaning up, and set `model.addsToRecentDocuments = false`.
- `LocalizationTests` reads `Arnuo/Localizable.xcstrings` and the source from the repo. Every user-facing string needs translations in all 30 languages (the list matches `CFBundleLocalizations`), or this test fails.
