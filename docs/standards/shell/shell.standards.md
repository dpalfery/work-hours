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
the macOS packaging scripts in `packaging/` (`build.sh`, `install.sh`,
`notarize.sh`), which build, sign, install and notarize "Work Hours.app".
Agents and skills resolve this document as `<shell-coding-standard>` in
the repository root `AGENTS.md`. This is a first draft, written from the
three existing scripts; validate it against the scripts before promoting
it to `current`.

## Naming and layout

**Shell:** zsh (`#!/bin/zsh`). Every script starts with `set -euo
pipefail`. Scripts live in `packaging/` and are named for the job they
do: `build.sh`, `install.sh`, `notarize.sh`.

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
verified by execution:

- `zsh -n` parses every script (the gate; see Commands). Note that
  `zsh -n` only parses — it does not catch runtime errors.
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

```bash
zsh -n packaging/build.sh packaging/install.sh packaging/notarize.sh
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

**Destructive operations:** `rm -rf` only ever targets paths the script
itself staged (`$STAGE`, `$BACKUP`, `dist/` outputs), never user data,
and every `rm -rf` guards its variable with `${VAR:?}` so an empty
variable aborts instead of deleting a parent path. `install.sh` never
touches `~/Library/Application Support/WorkHours`.

## Done checklist

The checks in Testing are the done criteria — do not duplicate them
here.
