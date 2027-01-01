# Work Hours

A macOS menu bar app that works out your hours per project from evidence already on your Mac.

## Install

Requirements: macOS 15 or later, the Xcode command line tools, and Swift 6.2 or later (the minimum required by both SwiftPM packages).

### Build and sign

```sh
./packaging/build.sh
```

This makes a release build of `WorkHoursApp`, draws the app icon (a clock face) with
`packaging/make-icon.swift`, assembles `dist/Work Hours.app` (bundle ID `com.dpalfery.workhours`,
`LSUIElement`, minimum macOS 15) and signs it with the "Developer ID Application" identity for team
`J2UNNQ466J`, hardened runtime and a timestamp. The version comes from `VERSION`, or from `git describe` when that file is absent.

On the first build, Swift Package Manager downloads [swift-app-usage](https://github.com/arraypress/swift-app-usage)
and [swift-sqlite-reader](https://github.com/arraypress/swift-sqlite-reader). The project pins their
versions in `Package.swift` and their revisions in `Package.resolved`. The app bundle includes both licenses.

The bundle ID and signing identity stay the same across updates, so once you grant Full Disk Access
in System Settings > Privacy & Security > Full Disk Access the permission is kept after updating.

The first time, macOS asks to use the signing key: enter your login password and choose **Always Allow**.
Until then `build.sh` waits. To sign with another certificate, set `WORKHOURS_SIGN_IDENTITY`. The personal
Mac uses its Apple Development certificate; keep using the same one there, or macOS asks for Full Disk
Access again:

```sh
WORKHOURS_SIGN_IDENTITY=$(security find-identity -v -p codesigning | awk '/Apple Development/{print $2; exit}') ./packaging/build.sh
```

### Install

```sh
./packaging/install.sh
```

It quits the running copy, stages the new app next to `~/Applications/Work Hours.app`, verifies it
with `codesign --verify --strict`, swaps it into place in one step (keeping the old copy until the
new one verifies), removes the old copy and starts the app. It never touches
`~/Library/Application Support/WorkHours`. Options: `--target DIR` installs into another folder,
`--source APP` installs a different bundle, and `--no-start` skips launching it.

### Notarize

On the release operator's Mac:

```sh
./packaging/notarize.sh --profile workhours-notary
```

The script submits `dist/Work Hours.app` with the named `notarytool` keychain profile, staples the
ticket and writes `dist/WorkHours.zip`. If the profile does not exist it stops and prints the
interactive `xcrun notarytool store-credentials` command to create it. Credentials stay in the keychain and are
never stored in this repository.

### Release

Signed, notarized releases are distributed from GitHub Releases: a Homebrew Cask
(`dpalfery/homebrew-work-hours`) preferred, or a verified curl install. First
installs go to `/Applications/Work Hours.app` and grant Full Disk Access fresh;
the local `install.sh` default above (`~/Applications`) is unchanged. The full
release, cask, curl, first-launch and removal procedure — including the
per-file zsh verification gate — is in the
[packaging and release runbook](docs/packaging-runbook.md).

## Setup

- [Setting up Work Hours by hand](docs/setup.md): every key and its default, worked examples, and how to fix problems.
- [Setup file JSON Schema](docs/setup-file.schema.json): the machine-readable shape of the setup file.
- [Let an AI assistant write your setup file](docs/setup-with-ai.md): what to paste, what it will ask and read, and how to import the result.
- [Work Hours setup skill](docs/skills/work-hours-setup/SKILL.md): the instruction file for an assistant that uses only a shell.

What is planned and where it stands: [docs/features](docs/features/README.md).

## Supply chain checks

OpenSSF Scorecard runs in two places with different scopes. The Scorecard workflow runs a full scan on pushes to `main` and on a weekly schedule. It uploads SARIF to GitHub code scanning and as a workflow artifact, with no external publication.

The CI pull request job runs a subset of checks and provides an informational score for that commit in the job summary, with a JSON artifact. Compare that score only against runs that use the same set of checks.

Separate dependency vulnerability checks continue to run in CI.

## License

MIT. See [`LICENSE`](LICENSE).
