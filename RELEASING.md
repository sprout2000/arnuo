# Releasing Bizen

This is the release checklist for maintainers. Each release ships two zip files: one for Macs with Apple silicon (`arm64`) and one for Intel-based Macs (`x86_64`).

`scripts/release.sh` takes care of the steps that are easy to get wrong: tagging the right commit, archiving both architectures and checking the exported app before zipping it. Signing and notarization are done in Xcode.

## 1. Bump the version

Update `MARKETING_VERSION` (for example `0.7.2`) and `CURRENT_PROJECT_VERSION` (the date, for example `20261128`; add `.1`, `.2` … for more releases on the same day) for the Bizen target, in both Debug and Release. Merge the change into `main`.

- Patch version (`0.7.x`): bug fixes and small changes
- Minor version (`0.x.0`): new features

## 2. Tag the release

```sh
git switch main
git pull
scripts/release.sh tag
```

This checks that `main` is clean and up to date, then tags the latest commit as `v<version>` and pushes the tag. If the tag already points to another commit, it stops, because the version was probably not bumped.

## 3. Archive both architectures

```sh
scripts/release.sh archive
```

This creates `Bizen-<version>-arm64.xcarchive` and `Bizen-<version>-x86_64.xcarchive` on the Desktop and opens them in Xcode's Organizer.

## 4. Export and zip each architecture

Do this once for each archive:

1. In the Organizer, select the archive and click **Distribute App**. Sign and notarize it, and export `Bizen.app` to `~/Downloads`.
2. Run the zip command for that architecture:

   ```sh
   scripts/release.sh zip arm64     # for the arm64 archive
   scripts/release.sh zip x86_64    # for the x86_64 archive
   ```

   This checks the architecture and version of `~/Downloads/Bizen.app`, creates `~/Downloads/Bizen-<version>-<arch>.zip` and then removes `Bizen.app`, so that the next export cannot be mixed up with it.

## 5. Publish the release

1. On GitHub, draft a new release for the tag `v<version>`.
2. Attach both zip files.
3. Write the release notes, ending with:

   ```markdown
   ### Requirements

   - macOS 14 Sonoma or later
   - A Mac with Apple silicon (`arm64`) or an Intel processor (`x86_64`)

   The app is signed and notarized by Apple.
   ```

4. Click **Publish release**.
