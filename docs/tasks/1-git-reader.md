---
id: tasks/1-git-reader
title: "Task 1: git reader"
doc-type: plan
status: superseded
component: GitReader
owner: 'dave'
last-reviewed: 2026-12-31
---

> **Deprecated.** Superseded by the archived plan [`1-initial-scaffold`](../archive/plans/1-initial-scaffold.md). Do not use as current guidance.

# Task 1: git reader

Folder: `Sources/GitReader`, `Tests/GitReaderTests`.

Build `public struct GitReader: EvidenceReader`.

- Find repositories under `context.home`, at most 6 folders deep, including worktrees (where `.git` is a file). Skip `Library`, `node_modules`, `.Trash`, caches and tool-managed folders (`.codex`, `.oh-my-zsh`, `.cargo`, `.fresh`, `.dotfiles`).
- Many folders are worktrees or clones of one repository. Read each git common directory once. The same commit in two clones is one piece of evidence: the ID is `Evidence.id(.commit, sha)`.
- Project: match on remote URL plus folder path; else `repo:<name>` from the remote's last path component without `.git`; else from the folder. Strip credentials from URLs before using them anywhere.
- Commits: all refs, author name or email passes `context.isMe`, time is the author date, `kind: .commit`. `localDetail` is the subject line.
- Reflog, `kind: .gitAction`: checkout, merge, rebase, pull, cherry-pick, reset and push ("update by push"). Not fetches or commits. Collapse to one per project per minute, and include the machine in the ID.
- Run `/usr/bin/git` with `Process`, arguments as an array, never a shell. Set `GIT_OPTIONAL_LOCKS=0`. Drain output while the process runs so large logs cannot deadlock, and stop a repository that takes longer than 30 seconds with a warning.

Tests create real repositories in a temporary folder with fixed dates and a local identity: two clones sharing commits, a worktree, another author, a credential in the remote URL, an empty repository, a corrupt one, and interval edges.
