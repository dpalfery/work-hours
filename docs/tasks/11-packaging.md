---
id: tasks/11-packaging
title: "Task 11: build, sign, install"
doc-type: plan
status: superseded
component: Packaging
owner: 'dave'
last-reviewed: 2026-12-31
---

> **Deprecated.** Superseded by the archived plan [`1-initial-scaffold`](../archive/plans/1-initial-scaffold.md). Do not use as current guidance.

# Task 11: build, sign, install

Folder: `packaging/`, plus the "Install" part of `README.md`.

- `packaging/build.sh`: release build of `WorkHoursApp` as `dist/Work Hours.app`, bundle ID `com.dpalfery.workhours`, `LSUIElement`, minimum macOS 15, version from `git describe` or a `VERSION` file, 
- Sign with the "Developer ID Application" identity for team `J2UNNQ466J`, hardened runtime, timestamp, and no entitlements beyond what the app needs. A stable identity and bundle ID keep the Full Disk Access permission across updates.
- `packaging/install.sh`: quit the running copy, replace `~/Applications/Work Hours.app` in one step, keep the old one until the new one passes `codesign --verify --strict`, and start it. It never touches `~/Library/Application Support/WorkHours`.
- `packaging/notarize.sh`: for the Contoso Mac. Submits with a named `notarytool` keychain profile, staples, and makes a zip. It stops with clear instructions if the profile does not exist. Do not run it or create credentials.
- An app icon drawn by a small Swift script (a clock face, light and dark), no outside images.
- Scripts are `zsh` with `set -euo pipefail`, quote every path, and are safe to run twice.

Check: build, verify the signature, launch from `dist`, confirm the process runs and the menu bar item appears, quit. Build twice and show that `codesign -d -r-` prints the same designated requirement both times.
