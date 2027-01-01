---
id: tasks/2-session-readers
title: "Task 2: AI session readers"
doc-type: plan
status: superseded
component: SessionReaders
owner: 'dave'
last-reviewed: 2026-12-31
---

> **Deprecated.** Superseded by the archived plan [`1-initial-scaffold`](../archive/plans/1-initial-scaffold.md). Do not use as current guidance.

# Task 2: AI session readers

Folder: `Sources/SessionReaders`, `Tests/SessionReadersTests`. The formats were checked against real files.

Build one `EvidenceReader` each: `ClaudeReader`, `CodexReader`, `OpenCodeReader`, `CopilotReader` (CLI and app session state, plus VS Code, VS Code Insiders and Cursor chat sessions), `AntigravityReader` (app, IDE and `agy`).

- The session's working folder decides the project, using `matcher.project(forFolder:)`. It can change during a session. For a neutral or unknown folder, use the project whose paths the session mentions most, if it has at least 3 mentions and 60% of them.
- A prompt the user typed is `.prompt`, at its own time. Everything else (tool results, subagents, task notifications, hooks, injected instructions) is `.agentActivity`, collapsed to one per tool, project and 5 minutes.
- Claude: `origin.kind == "human"` means typed. Files with no `origin` at all are older: there, a user message counts as typed if it is not a sidechain, not meta, not a tool result and does not start with `<`.
- Codex: ignore user messages in subagent sessions and ones starting with `<` or `# AGENTS.md`.
- OpenCode: support both `session_v2`/`session_message` and the older `session`/`message` tables. Child sessions are agent activity.
- Read large JSONL files line by line. Skip files last modified before the interval starts.
- IDs use the tool plus the message's own ID, or its time if it has none, and the machine. `localDetail` is at most the first 80 characters of a prompt.
- A tool that is not installed throws `ReaderError.notInstalled`.

Tests: each format, typed against automated, a folder change mid-session, a neutral folder resolved by mentions, a damaged line, a missing tool, and interval edges.
