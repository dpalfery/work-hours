---
id: rules/never-touch-real-user-data
title: Never touch real user data
doc-type: rule
status: current
owner: 'dave'
last-reviewed: 2026-12-31
---

# Never touch real user data

Tests and fixtures use made-up data built in a temporary folder. Never
open the user's real data: nothing under the real `~/Library`, `~/.claude`,
`~/.codex`, `~/.gemini`, `~/.copilot`, `~/.local`, `~/git`, or OneDrive,
and nothing in `local/`. Use `ReaderContext.home` so tests point at a
fixture home.

This applies to every task, including manual checks. If a check needs
real data, stop and ask.
