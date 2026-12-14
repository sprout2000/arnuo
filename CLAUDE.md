## Workflow
- Work on the `claude` branch, commit and push. I merge PRs on GitHub.
- Commit messages in English, with a prefix like `fix:` / `feat:` in the subject.
- Don't touch code signing or notarization; I handle that in Xcode.

## Build & test
- Test: `xcodebuild test -project Arnuo.xcodeproj -scheme Arnuo -destination 'platform=macOS'`
- Always run the tests before committing.
- Target macOS 14+, Swift 6. Keep `Localizable.xcstrings` (30 languages) in sync with UI text changes.
- Spec lives in `docs/SPEC.md`; update it when behavior changes.
