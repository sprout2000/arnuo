# Releasing Arnuo

How a new version goes from `main` to GitHub Releases. `scripts/release.sh` does the checks and the repetitive steps; signing and notarization are done by hand in Xcode's Organizer, never by the script.

Each release ships two zips, one per architecture: `Arnuo-<version>-arm64.zip` and `Arnuo-<version>-x86_64.zip`.

## 1. Bump the version

Choose the next version (`0.MINOR.PATCH` while Arnuo is below 1.0):

- **Minor** (`0.10.19` → `0.11.0`): the release adds something users can see or do, or deliberately changes a behavior the spec describes. For example, a new format, a new editor tool or adjustment, a new setting, or a changed default. These usually come with `feat:` commits or a change to `docs/SPEC.md` beyond wording fixes.
- **Patch** (`0.10.19` → `0.10.20`): everything else, meaning bug fixes, performance work, refactoring, tests and documentation. A fix that makes the app behave as the spec already says is a patch.

If unsure, look at `git log --oneline v<last version>..main`. With no `feat:` commit and no behavior change in the spec, it's a patch.

On the `claude` branch, in one commit (`chore: bump version to <version>`):

- `Arnuo.xcodeproj/project.pbxproj`: `MARKETING_VERSION` and `CURRENT_PROJECT_VERSION` in the app target's Debug and Release configurations (two places each).
  - The build number is `YYYYMMDD.n`: the date of the release, and `n` counting from 1 for each build made that day.
- `docs/SPEC.md`: the version and build at the top, and the version in the sentence below them.
- `docs/SPEC.ja.md`: the same, in the Japanese translation.
- `README.md`, if the release changes something users see that the README describes.

Run the full test suite, open a pull request and merge it.

## 2. Tag

```sh
git switch main && git pull
scripts/release.sh tag
```

This checks that `main` is clean and the same as GitHub's, then tags the latest commit with `v<version>` (read from `MARKETING_VERSION`) and pushes the tag. If the tag is already on another commit, it stops: the version was probably not bumped.

## 3. Archive

```sh
scripts/release.sh archive
```

This makes a Release archive for arm64 and another for x86_64 on the Desktop (`Arnuo-<version>-<arch>.xcarchive`) and opens both in the Organizer. It refuses to run unless the tag from step 2 is on the latest `main`.

## 4. Sign, notarize and zip

For each archive, one at a time:

1. In the Organizer, choose **Distribute App** to sign and notarize it, and export `Arnuo.app` to `~/Downloads`.
2. Run `scripts/release.sh zip arm64` (or `zip x86_64`).

`zip` checks that the exported app is built for that architecture and has the project's version, writes `~/Downloads/Arnuo-<version>-<arch>.zip`, and then removes `Arnuo.app` so it can't be mixed up with the other architecture's export.

## 5. Publish on GitHub

Create the release on the tag with both zips, marked as the latest:

```sh
gh release create v<version> --verify-tag --title v<version> --latest \
  --notes-file notes.md \
  ~/Downloads/Arnuo-<version>-arm64.zip ~/Downloads/Arnuo-<version>-x86_64.zip
```

The release notes follow this form. Each item says what a user notices, not how the code changed:

```markdown
## What's Changed

### Fixes
- …

**Full Changelog**: https://github.com/sprout2000/arnuo/compare/v<previous>...v<version>
```

When the release also adds or improves behavior, list that under `### Improvements`, before `### Fixes`.

## 6. Clean up

Delete the two `.xcarchive` folders from the Desktop once the release is published.
