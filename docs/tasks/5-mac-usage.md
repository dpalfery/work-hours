---
id: tasks/5-mac-usage
title: "Task 5: Mac usage and browser history"
doc-type: plan
status: superseded
component: MacUsageReader
owner: 'dave'
last-reviewed: 2026-12-31
---

> **Deprecated.** Superseded by the archived plan [`1-initial-scaffold`](../archive/plans/1-initial-scaffold.md). Do not use as current guidance.

# Task 5: Mac usage and browser history

Folder: `Sources/MacUsageReader`, `Tests/MacUsageReaderTests`.

`AppUsageReader`: which app was in front, `kind: .appFocus`, `app` is the bundle ID, `project` nil.
- Use the vendored `AppUsage` library (Biome `ScreenTime.AppUsage`), pointed at `context.home`. Read its source in `Vendor/swift-app-usage`; it also has a writer for test files.
- If Biome has nothing for a day, fall back to `/app/usage` in `knowledgeC.db` for that day and say so in the note.
- Leave out the lock screen and screen saver (`com.apple.loginwindow`, `com.apple.ScreenSaver.Engine`). Join stretches of the same app less than 60 seconds apart.
- Add an independent check in the tests: a second, minimal SEGB v2 decoder written in the tests, compared with the library on the same generated files, including deleted entries, a bad checksum and a truncated file.

`BrowserReader`: Chrome, Edge, Brave and Arc (`History` in every profile) and Safari (`History.db`).
- `kind: .webVisit`. Match the project on title plus URL without its query or fragment. Drop visits that match nothing: do not return them or mention them, only count them.
- Chrome times are microseconds since 1601; Safari times are seconds since 2001.
- Collapse repeat visits to one URL within a minute. `localDetail` is the title, at most 80 characters.

`FullDiskAccess`: `public static func isGranted(home: URL) -> Bool`, a silent check that tries to open a protected file, and `public static let settingsURL` for the Full Disk Access page in System Settings.

A refusal throws `.needsFullDiskAccess`; a missing browser is skipped. One unreadable browser must not lose the others.
