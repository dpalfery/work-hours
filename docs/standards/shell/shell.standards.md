---
id: standards/shell
title: shell coding standard
doc-type: coding-standard
status: draft
technology: shell
owner: 'dave'
last-reviewed: 2026-12-31
---

# shell coding standard

How shell scripts are written in this repository. The only shell code is
the macOS packaging scripts in `packaging/` — `build.sh`, `install.sh`
and `notarize.sh` for local build, install and notarization, plus
`release.sh`, `install-release.sh` and `curl-install-recipe.sh` for
qualified GitHub Releases and first installs, and the focused
`test-release.sh` / `test-install-release.sh` checks. They build, sign,
install, notarize and publish "Work Hours.app". Agents and skills
resolve this document as `<shell-coding-standard>` in the repository
root `AGENTS.md`. This is a first draft, written from the existing
scripts; validate it against the scripts before promoting it to
`current`.

## Naming and layout

**Shell:** zsh (`#!/bin/zsh`). Every script starts with `set -euo
pipefail`. Scripts live in `packaging/` and are named for the job they
do: `build.sh` (local build and sign), `install.sh` (local install,
with `--first-release` for a no-clobber first install),
`notarize.sh` (submit, staple, zip), `release.sh` (qualified release
payload only), `install-release.sh` (verified GitHub Release
downloader), `curl-install-recipe.sh` (the reviewed copyable curl
recipe — instructions, not a Release asset), and `test-release.sh` /
`test-install-release.sh` (focused checks for the release and
install-release entry points). `release.sh` never creates tags or
calls GitHub; publishing is an owner operation.

**Layout:** Resolve the repository root from the script's own location
(`ROOT="${0:A:h:h}"`) and `cd` there where paths depend on it. Each
script is self-contained: no sourced shared library yet.

**Header:** A comment block at the top states what the script does, its
usage line, and any invariant a reader must know.

## Coding standards

**Helpers:** Every script defines `die()` — an error message on stderr
via `print -u2 -- "error: $1"` and `exit 1` — and, where it takes
options, a `usage()` function. Progress goes to stdout with `print --`;
errors and usage errors go to stderr. `print` is used, not `echo`.

**Options:** Accept both `--flag value` and `--flag=value` forms. Check
that a value is present before consuming it (`(( $# >= 2 )) || die
"--flag needs a value"`). `-h`/`--help` prints usage and exits 0;
unknown options print usage to stderr and die.

**Quoting:** Quote every path and expansion. No unquoted `$var`, no
backticks, no `eval`, no parsing `ls` output.

**Fail before mutating:** Check preconditions before changing anything —
files exist, signing identity present in the keychain, staged copy
passes `codesign --verify --strict`, notarytool profile present. If a
check fails, die with a message that says what to do next.

**Atomic replacement:** Stage beside the destination
(`.Work Hours.app.new`), verify the staged copy, keep the old copy
until the new one verifies, and restore the old copy on failure. Guard
the swap with an `EXIT` trap and `trap 'exit 130' INT TERM HUP` so an
interrupt rolls back instead of leaving a half-installed app.

**Release and first-install publication:** A qualified release is
published only after success — `notarize.sh` removes a stale
`dist/WorkHours.zip` before preflight (refusing a symlink or directory
there), submits from private scratch, requires an explicit Apple
`Accepted`, staples and validates, and only then forms the
distributable ZIP; `release.sh` assembles the D7 payload in a private
stage and publishes the new output directory last. A failure leaves no
final ZIP, no submission ZIP and no publishable new output.
`install.sh --first-release` never uses `mv -n` (check-then-rename):
it stages in a private mode-0700 directory beside the destination,
re-verifies strictly, and publishes through the staged helper's
`--packaging-exclusive-rename` mode (`renamex_np` with `RENAME_EXCL`;
helper exit `0` rename, `3` conflict, `2` invalid invocation, `1`
other failure, no fallback). A destination that appears during
publication is a conflict that leaves the existing path untouched.

**Idempotence:** Scripts are safe to run twice: remove the stage/backup
first, `rm -f` outputs before recreating them, and never append to
state that a second run would duplicate.

**macOS specifics:** Use BSD tools as they exist on macOS (`ditto`,
`codesign`, `notarytool`, `stapler`, `security`, `pgrep`/`pkill`).
Wait for a process to exit with a bounded poll loop (for example, 50
tries at 0.2 seconds), then die with guidance instead of waiting
forever.

## Testing

There is no shell test framework in this repository. Scripts are
verified by execution, with focused zsh checks for the release
paths:

- `zsh -n` parses every script, **one file per invocation** (see
  Commands). Note that `zsh -n` only parses — it does not catch
  runtime errors. CI runs the syntax loop, both zsh suites and
  unsigned release builds. Repeat the loop and suites locally on the
  qualified release SHA. The release operator still verifies signing,
  notarization and distribution as described in the release runbook.
- `packaging/test-release.sh` covers `release.sh` and
  `notarize.sh`: stapled-only publication, refused unqualified
  inputs, release-identity mismatch, and no artifact left on
  failure — with boundary doubles, no real signing or Apple
  services.
- `packaging/test-install-release.sh` covers
  `curl-install-recipe.sh`, `install-release.sh` and
  `install.sh --first-release`: verified assets only, untrusted
  bootstrap/downloads and invalid bundles rejected, existing or
  concurrently created destinations refused, failed first installs
  cleaned, and legacy install behaviour preserved.
- The first-install helper contract is pinned by
  `swift test --filter HoursAppTests.ExclusiveInstallRenameTests`.
- `packaging/build.sh` run twice must print the same designated
  requirement from `codesign -d -r-` both times.
- `packaging/install.sh --target <throwaway-dir> --no-start` installs
  into a throwaway folder without launching, verifies the staged and
  installed copies, and leaves the previous copy in place when
  verification fails.
- `packaging/notarize.sh` is run only after a build, stops with
  instructions when the keychain profile is missing, and staples the
  ticket and re-zips the app after a successful submission.

`shellcheck` is **not** usable here: it does not support zsh
(SC1071). Do not claim a script is shellcheck-clean; run `zsh -n`
and execute it.

## Commands

```zsh
set -euo pipefail
for script in packaging/{build,notarize,release,test-release,curl-install-recipe,install-release,install,test-install-release}.sh; do
  /bin/zsh -n "$script"
done
/bin/zsh packaging/test-release.sh
/bin/zsh packaging/test-install-release.sh
```

The Swift helper contract:

```sh
swift test --filter HoursAppTests.ExclusiveInstallRenameTests
```

## Security and data handling

**Credentials and signing:** Signing and notarization credentials live
only in the keychain (named `notarytool` profile, "Developer ID
Application" identity). Scripts never read, store, print, or write
passwords or tokens to files; overrides such as `WORKHOURS_SIGN_IDENTITY`
or `NOTARYTOOL_PROFILE` come from the environment. Always sign with
hardened runtime and timestamp, with a stable identity and bundle ID
(`com.dpalfery.workhours`) so the Full Disk Access grant survives
updates, and verify with `codesign --verify --strict` before and after
every install or notarization step. Require a Developer ID signature
before submitting to notarization; refuse Apple Development builds.
A missing `notarytool` profile is provisioned out of band with an
interactive `xcrun notarytool store-credentials` prompt — never with a
password on the command line, in a file, or in this repository.

**Release trust:** Curl installs are authenticated out of band before
any downloaded code runs: the tag and the SHA-256 pins for
`install-release.sh`, `WorkHours.zip`, and `install.sh` come from a
separately authenticated message from the known owner, never from the
download, a release page, or mutable tap HEAD. Pins are lowercase
64-hex and validated before any network access; downloads accept
HTTPS only, with at most one manual redirect to
`release-assets.githubusercontent.com`. Never pipe `curl` output into
a shell, never source or execute `release.txt` (it is metadata, not a
trust root), and never disable Gatekeeper or alter TCC state.

**Destructive operations:** `rm -rf` only ever targets paths the script
itself staged (`$STAGE`, `$BACKUP`, `dist/` outputs), never user data,
and every `rm -rf` guards its variable with `${VAR:?}` so an empty
variable aborts instead of deleting a parent path. `install.sh` never
touches `~/Library/Application Support/WorkHours`.

## Done checklist

The checks in Testing are the done criteria — do not duplicate them
here.
