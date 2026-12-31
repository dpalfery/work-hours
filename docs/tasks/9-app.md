---
id: tasks/9-app
title: "Task 9: app logic, menu and setup"
doc-type: plan
status: superseded
component: HoursApp
owner: 'dave'
last-reviewed: 2026-12-31
---

> **Deprecated.** Superseded by the archived plan [`1-initial-scaffold`](../archive/plans/1-initial-scaffold.md). Do not use as current guidance.

# Task 9: app logic, menu and setup

Folders: `Sources/HoursApp` (logic, tested), `Sources/WorkHoursApp` (views), `Sources/hoursctl`, `Tests/HoursAppTests`.

A menu bar app with no Dock icon. It works out the hours each day without being asked, and the user checks them.

**Collector** (`HoursApp`)
- Runs every reader off the main thread for whole days, from the oldest unconfirmed day in the last 7 up to now, and stores each reader's result with `HoursStore.replaceEvidence`, passing the kinds that reader owns.
- If a reader throws, keep its earlier evidence and record the error. Never replace good evidence with nothing because a read failed. `notInstalled` is not an error.
- One run at a time. Record per reader: last success, note, warnings, error, duration.
- At launch, before any file access, call `setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)`, so reading never downloads from OneDrive.

- `replaceEvidence` deletes what a reader no longer reports, so the kinds passed must belong to that reader alone. Several session readers share `.prompt` and `.agentActivity`, and calls and journals may share kinds too: run readers that share a kind as one group, and store the group only if every reader in it succeeded or was not installed. If one failed, add what the others found with `keepingMissing: true`.
- When the app version differs from the one that last ran, set the sync cursor back to 0, so records an older version could not read are fetched again.

**Schedule**
- Once a day at a time the user can change (default 7:00 AM local), in a pure function: given now, the last run and the setting, is a run due? If the Mac was asleep or the app closed, run at the next chance. Check every minute and on wake.
- Sync before and after a run if sync is set up, and every 15 minutes. A sync failure is shown but never blocks a run.

**AppModel** (`@MainActor @Observable`, `HoursApp`)
- Holds what views need: results per day (calculated by `Engine` from stored evidence, rules, codes and corrections, or the confirmed result), week totals, days that need review, reader status, sync status, permission state, running state.
- Recalculates when the store's `changes` fires, off the main thread, joining bursts. Confirmed days never change.
- Takes the store, readers, clock and defaults through its initializer so tests need no real data.
- Functions for the screens: `runNow()`, `confirm(day)`, `unconfirm(day)`, `correct(start:end:code:)`, `removeCorrection(id:)`, `saveCodes`, `saveRules`, `saveProjects`, `preview(rules:days:)` (totals before and after a rule change, without saving), `evidence(for allocation:)`.

**Views**
- `MenuBarExtra` in window style: yesterday's and this week's hours per code, hours that need review, a line for problems, then buttons: Review…, Run now, Settings…, Quit. The icon changes while running, when a permission is missing, and when days wait for review.
- Setup window, shown on first launch or when Full Disk Access is missing: explain in two sentences what is read and that it stays on this Mac, a button that opens `FullDiskAccess.settingsURL`, and a check every 2 seconds that moves on when access is granted and the setup step is done. macOS may need the app restarted: offer a Relaunch button. "Continue without it" is allowed; say what will be missing.
- Start at login through `SMAppService`, on after the first launch, with a switch in Settings.
- Placeholder windows for Review and Settings with stable IDs (`review`, `settings`); task 10 fills them.

**hoursctl**: add `day <date>` and `month <yyyy-mm>`, which read, calculate and print hours per code, project and confidence, using a temporary store. No titles, prompts or file names in the output.

Store: `~/Library/Application Support/WorkHours/hours.sqlite`. If it cannot be opened, show an error; never delete or recreate it.

Tests: the schedule (sleep, clock change, changed time, first launch), a failing reader keeping earlier evidence, confirmed days staying fixed, recalculation after a rule change, preview not saving, one run at a time.
