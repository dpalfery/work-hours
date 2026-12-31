---
id: tasks/readme
title: Rules for every task
doc-type: index
status: superseded
owner: 'dave'
last-reviewed: 2026-12-31
---

> **Deprecated.** The task briefs were consolidated into the archived plan [`1-initial-scaffold`](../archive/plans/1-initial-scaffold.md). The common rules below await a decision on their final home; do not use this file as current guidance.
# Rules for every task

1. Work only in the worktree and the folders your task names. Do not edit `Package.swift`, `Sources/HoursCore`, `Vendor` or another module. If the shared formats block you, stop and say why.
2. Read `Sources/HoursCore/*.swift` first. They are the contract.
3. Tests come first and use made-up data built in a temporary folder. Never open the user's real data: nothing under the real `~/Library`, `~/.claude`, `~/.codex`, `~/.gemini`, `~/.copilot`, `~/.local`, `~/git`, or OneDrive, and nothing in `local/`. Use `ReaderContext.home`.
4. Readers are strictly read-only. Copy a live SQLite database (with `-wal` and `-shm`) to a temporary folder before opening it, and delete the copy. The vendored `SQLiteReader` does this.
5. One bad line, file or row must not lose the rest. Skip it and add a short warning. Never put titles, prompts or file contents in warnings.
6. `localDetail` may hold a short human-readable hint. Nothing else may hold titles, prompt text or transcript text.
7. Swift 6 language mode, no new dependencies, no force-unwraps on input data. Match the style in `HoursCore`: 4-space indent, short doc comments, only where they add something.
8. Done means `swift build` has no warnings from your module and `swift test` passes in full. Commit on your branch with a clear message. Do not push, merge or touch other branches.
9. Reply with: files changed, tests added, the exact result line of `swift test`, and anything you were unsure of or left out. Do not claim something you did not run.
