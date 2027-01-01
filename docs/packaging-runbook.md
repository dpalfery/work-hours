---
id: packaging-runbook
title: Packaging and release runbook
doc-type: runbook
status: current
component: Packaging
source-root: packaging
owner: 'dave'
last-reviewed: 2026-12-31
code-refs:
  - ExclusiveInstallRename
---

# Packaging and release runbook

How a signed, notarized Work Hours release is prepared on the release
operator's Mac, published to GitHub Releases, and installed for the first
time. This is the canonical record for the EPAM release pipeline: the plan
that introduced it is archived after review, this runbook stays.

Distribution is GitHub Releases only. There are two install channels, both
consuming the same version-pinned, stapled ZIP:

- **Homebrew Cask (preferred)** — from the third-party tap
  `dpalfery/homebrew-work-hours`.
- **Verified curl install** — no Homebrew required, but never a pipe of
  downloaded code into a shell.

Neither channel needs Tailscale, a signing Keychain, a build toolchain, or
any credential on the installing Mac. Tailscale is only a fallback for
separately approved operator access, never a distribution dependency.
Installing Macs need no Xcode, Swift, or `uv`: the app is prebuilt.

The bundle ID is always `com.dpalfery.workhours` and the signing identity
is always a Developer ID Application for team `J2UNNQ466J`. A stable
bundle ID and signer are what let a Full Disk Access grant survive later
updates. The macOS floor is 15 (Sequoia); macOS 26 and 27 are supported
targets, subject to the owner smoke in
[Owner acceptance](#owner-acceptance-not-automated-verification) — a
floor is not test evidence.

```mermaid
flowchart LR
    CI["GitHub Actions: green CI Summary for the exact SHA"] --> Prep["Operator Mac: packaging/release.sh<br/>build, sign, notarize, staple"]
    Prep --> Release["GitHub Release on dpalfery/work-hours<br/>WorkHours.zip, install-release.sh, install.sh, release.txt"]
    Release --> Brew["Homebrew Cask<br/>dpalfery/homebrew-work-hours"]
    Release --> Curl["Verified curl recipe<br/>out-of-band pins first"]
    Brew --> App["/Applications/Work Hours.app"]
    Curl --> App
    App --> FDA["First launch: fresh Full Disk Access grant"]
```

## Release eligibility and creation

Only the release operator, on their own Mac, prepares a release. Signing
and notarization credentials live only in that Mac's Keychain — a named
`notarytool` profile, default `workhours-notary`
(`NOTARYTOOL_PROFILE` overrides it), and the Developer ID Application
identity. GitHub Actions holds no signing secrets and never transfers or
installs anything; it only qualifies the source.

Before preparing:

1. Confirm a green `CI Summary` for the exact, intended full SHA on
   `main` (record the run ID/attempt and head SHA). Do not release from
   a pull-request merge head or from a draft branch.
2. Confirm the target's CPU architecture (`arm64` or `x86_64`) and the
   highest previously distributed `CFBundleVersion` for this bundle ID.
   Use `0` for the previous build only when no prior distribution is
   verified; for a legacy release with no manifest, inspect the prior
   signed bundle.
3. Use a fresh, clean, full-history checkout at that SHA. A dirty or
   shallow checkout is refused, as is a checkout whose HEAD differs from
   the requested SHA.
4. Run the [local verification gate](#local-verification-gate) on that
   SHA. CI runs both zsh regression suites and release builds without
   signing, but it cannot substitute for the local gate or the owner
   checks below.

```sh
packaging/release.sh --commit <full-sha> --version <MAJOR.MINOR.PATCH> \
    --previous-build <integer> --target-arch <arm64|x86_64> \
    --output <new-private-dir>
```

Both `--flag value` and `--flag=value` forms are accepted. The output
directory must not already exist.

`release.sh` refuses, before publishing anything, when any of these
disagree or are missing:

- the committed `VERSION` at the SHA, the requested `--version`, and
  the built `CFBundleShortVersionString`;
- a local tag `v<version>` that already points at a different commit;
- the build number, which must be strictly greater than
  `--previous-build`;
- the required `--target-arch` slice in **both** the `WorkHoursApp`
  binary and the bundled `hoursctl` helper;
- Developer ID signing for the app and helper: `codesign --verify
  --strict`, team `J2UNNQ466J`, bundle/helper identifiers, and the
  designated requirement — checked before and after stapling.

It builds with `packaging/build.sh` and notarizes with
`packaging/notarize.sh`. Notarization is fail-closed: a stale
`dist/WorkHours.zip` is removed before preflight (refusing to remove a
symlink or a directory at that path), the submission ZIP lives in
private scratch, Apple must return an explicit final `Accepted`, and
the ticket must staple and validate before the distributable ZIP is
formed. A rejected submission, a failed staple, or a failed validation
leaves no final ZIP, no submission ZIP, and no publishable new output.
Apple Development signatures are refused for distribution.

`release.sh` never creates, moves, or pushes tags and never calls
GitHub. On success it publishes exactly one new output directory
containing the D7 payload (see below). A failing run publishes nothing.

## Publishing a GitHub Release

Publishing is an owner operation, only after `release.sh` succeeds:

1. Create the annotated tag at the qualified SHA, or verify an existing
   tag resolves to it:

   ```sh
   git tag -a "v$version" "$qualified_sha" -m "Work Hours $version"
   ```

   Then verify the remote tag dereferences to the same SHA.
2. Upload the D7 payload under that exact tag — never `latest`:
   `WorkHours.zip` (one stapled root `Work Hours.app`),
   `install-release.sh`, `install.sh`, and `release.txt`.
3. Review the allowlisted payload for public disclosure, including any
   embedded configuration; exclude local data and credentials.
4. Compare the uploaded bytes against the local pins. Record the source
   SHA, CI run, version, build, and hashes in the release notes.
5. Send the authenticated pin handoff for the curl channel (see
   [Curl install](#curl-install)) and only then advance the cask
   metadata.

Never retag an existing release and never replace a distributed asset;
publish a new version for corrections.

`release.txt` is `key=value` metadata, **not** a trust root — the curl
installer never reads, sources, or executes it:

| Field | Meaning |
|---|---|
| `commit` | Full 40-character SHA of the qualified checkout |
| `version` | `MAJOR.MINOR.PATCH` |
| `build` | Integer `CFBundleVersion` |
| `architectures` | Sorted common Mach-O architectures shared by the app and helper |
| `sha256` | SHA-256 of `WorkHours.zip` |
| `install_release_sha256` | SHA-256 of `install-release.sh` |
| `install_sha256` | SHA-256 of `install.sh` |

## Homebrew Cask

The cask lives in the new public, metadata-only tap
`dpalfery/homebrew-work-hours` as `Casks/work-hours.rb`
(`cask "work-hours"`); release assets stay on the public source
repository `dpalfery/work-hours`. There is no registration with
Homebrew and no approval process for a third-party tap — creating the
tap is the only step. Submitting to the official
`Homebrew/homebrew-cask` is not planned.

The cask must carry:

| Stanza | Required value |
|---|---|
| `version` | The exact D8 release version |
| `sha256` | The fixed SHA-256 of the release `WorkHours.zip` |
| `url` | Version-tagged URL on the source repository's Releases |
| `name`, `desc`, `homepage` | App name, description, public source page |
| `app` | `app "Work Hours.app"` |
| `depends_on macos:` | `:sequoia` (the macOS 15 floor) |
| `livecheck` | GitHub Releases, matching stable `vMAJOR.MINOR.PATCH` releases |
| `zap` | Exactly `zap trash: "~/Library/Preferences/com.dpalfery.workhours.plist"` — and nothing else |

The `zap` scope is deliberately narrow: only the bundle-ID preference
file. Never zap the application database, Application Support, shared
caches, Keychain, or TCC state.

```sh
brew tap dpalfery/work-hours
brew install --cask work-hours
brew audit --new --cask dpalfery/work-hours/work-hours
brew livecheck --cask dpalfery/work-hours/work-hours
```

Before the brew channel is declared available, the release owner must
pass the audit and livecheck above plus a disposable install and a
no-`--zap` uninstall. Brew installs into `/Applications`; keep
quarantine and normal Gatekeeper acceptance, and never place a curl
copy over a brew-managed app (one channel per machine).

## Curl install

The curl channel authenticates out of band before any downloaded code
runs. The release operator sends the exact tag and all three
SHA-256 pins — for `install-release.sh`, `WorkHours.zip`, and
`install.sh` — in a separately authenticated, verified-sender message
from the known owner, taken from the independently qualified local
output after the uploaded bytes were compared. Pins are never derived
from the target's GitHub download, a release page, or mutable tap
HEAD. Absent or malformed pins refuse the install before any network
access; every pin must be lowercase 64-hex.

The checked-in `packaging/curl-install-recipe.sh` is the reviewed,
copyable recipe. It is instructions, not a Release asset — it is not
one of the D7 files. Run it with the four authenticated arguments:

```sh
zsh packaging/curl-install-recipe.sh <tag> <bootstrap-sha256> <zip-sha256> <installer-sha256>
```

The recipe downloads `install-release.sh` over HTTPS with no automatic
redirects: a complete HTTP 200, or one manual 302 to an HTTPS
`release-assets.githubusercontent.com` URL, then HTTP 200 — anything
else fails closed. It verifies the bootstrap pin before executing
anything, then hands the ZIP and installer pins to the verified
`install-release.sh`.

`install-release.sh` accepts only the approved
`https://github.com/dpalfery/work-hours/releases/download/v<version>`
URL and the fixed asset names, under the same redirect policy. It
verifies both pins before extraction or execution, validates the ZIP
layout (one root `Work Hours.app`, no unsafe paths), and verifies the
extracted bundle strictly — `codesign --verify --strict` for app and
helper, bundle ID, Developer ID team `J2UNNQ466J`, designated
requirements, host-architecture slices, and an accepted
`source=Notarized Developer ID` Gatekeeper assessment. Only then does
it invoke the verified `install.sh --first-release --source
<extracted-app> --target /Applications --no-start`.

### First-release publication

`install.sh --first-release` publishes without ever clobbering an
existing path. It refuses an existing or dangling destination, stages
the app in a private mode-0700 directory beside the destination,
re-verifies the staged copy strictly, and publishes with the staged
`Contents/Helpers/hoursctl --packaging-exclusive-rename <source>
<destination>` mode — a kernel-exclusive `renamex_np` with
`RENAME_EXCL` (`ExclusiveInstallRename`). There is no fallback and no
check-then-rename: a destination created during publication is a
conflict, not an overwrite. Helper exit codes are `0` on rename, `3`
on destination conflict, `2` on invalid invocation, and `1` on other
OS/volume failures; the helper removes nothing. The endpoint needs no
new binary, service, dependency, or compiler — the helper is already
bundled and signed.

If verification fails after publication, the bundle is left in place
for owner inspection and confirmed uninstall, with an explicit error;
it is not silently deleted. On pre-publication failure, only the
attempt's own scratch is cleaned.

The legacy `install.sh` behaviour is unchanged outside
`--first-release`: default target `~/Applications`, `--target`,
`--source`, and `--no-start` still work, and it never touches
`~/Library/Application Support/WorkHours`.

## First launch, Full Disk Access and removal

A first install is a greenfield install: there is no prior copy and no
previous version to restore. On first launch the EPAM user grants
Full Disk Access fresh through the app's prompt and System Settings
(or an approved management flow). The installer never modifies TCC
state. Verify the fresh consent entry in System Settings and run a
GUI smoke (menu bar, expected version, consent UI) only in a clean
synthetic-use account or fixture Mac — never against real protected
data. The app's Full Disk Access indicator is heuristic: it can report
granted when only some paths are readable, so neither a green indicator
nor a fixture check proves access to all real sources.

Rollback is uninstall-only, using the original channel:

- **Brew:** quit the app, then
  `brew uninstall --cask dpalfery/work-hours/work-hours` — no `--zap`.
- **Curl:** quit the app, then remove only the confirmed
  `/Applications/Work Hours.app`.

Preserve all app data and credentials in both cases. The user may
remove the now-unused Full Disk Access entry through System Settings.
If `/Applications` is not writable, stop for approved access instead
of escalating privileges or creating a second copy.

## Local verification gate

CI now runs both zsh regression suites, the Swift tests, and release builds
of `WorkHoursApp` and `hoursctl` without signing. CI does not run the release
signing, notarization, tag, or publish steps, so focused evidence on the
qualified SHA is still required locally. The zsh suites need no signing,
network, brew, or GUI. The first Swift build needs network access to fetch the locked
packages. Check each script's syntax separately before running the suites.

```zsh
set -euo pipefail
for script in packaging/{build,notarize,release,test-release,curl-install-recipe,install-release,install,test-install-release}.sh; do
  /bin/zsh -n "$script"
done
/bin/zsh packaging/test-release.sh
/bin/zsh packaging/test-install-release.sh
```

The Swift helper contract is pinned by:

```sh
swift test --filter HoursAppTests.ExclusiveInstallRenameTests
```

`shellcheck` does not support zsh (SC1071); do not claim a script is
shellcheck-clean. Run `zsh -n` and the focused tests, and execute the
scripts.

## Owner acceptance (not automated verification)

These steps are owner-operated and are not proven by the task gates:

- Real signing and notarization with the Developer ID Keychain
  identity and `notarytool` profile; Apple acceptance and a validated
  staple for the published artifact.
- Tap creation: `Casks/work-hours.rb` in
  `dpalfery/homebrew-work-hours`, `brew audit --new --cask`,
  `brew livecheck --cask`, a disposable install, and a no-`--zap`
  uninstall.
- For each claimed macOS 26/27 and CPU combination, both channels on
  a clean synthetic-use account/fixture Mac: Gatekeeper acceptance,
  strict app/helper signature checks, GUI smoke, and the fresh
  System Settings consent entry. Record pass/fail per OS/arch/channel;
  an unexercised combination is not tested support.
- EPAM acceptance: the EPAM user's own consent confirmation and GUI
  smoke in the approved synthetic context. If it cannot be done, EPAM
  acceptance is unverified — do not substitute an indicator-only claim.
