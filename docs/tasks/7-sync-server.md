---
id: tasks/7-sync-server
title: "Task 7: sync service"
doc-type: plan
status: superseded
component: Sync server
owner: 'dave'
last-reviewed: 2026-12-31
---

> **Deprecated.** Superseded by the archived plan [`1-initial-scaffold`](../archive/plans/1-initial-scaffold.md). Do not use as current guidance.

# Task 7: sync service

Folder: `server/`. Contract: `docs/sync-api.md`.

Build `server/hours_server.py`: Python 3.9+, standard library only, one file, runs on Linux and macOS. `ThreadingHTTPServer` and SQLite in WAL mode. Options: `--db`, `--host` (default `127.0.0.1`), `--port` (default 8787), `--token-file`.

- Implement the contract exactly. Compare tokens in constant time. Check `Content-Length` before reading a body. Validate every record before writing any.
- Parse times before comparing them; do not compare text.
- `seq` never repeats or goes backwards, including with several pushes at once or after a restart.
- Set the database file to mode 600. Log method, path and status only, never bodies or tokens.
- Refuse a non-loopback `--host` unless `--allow-remote` is also given.
- Add `server/README.md`: running it, creating a token, `tailscale serve`, backup, and a systemd unit in `server/hours-server.service`.

Tests in `server/test_hours_server.py` with `unittest`, against a real server on a free port: every call and error, repeated and out-of-order pushes, ties, paging, deletes, simultaneous pushes, restart, and a rejected extra evidence key. Run them with `/usr/bin/python3 -m unittest discover -s server`.

This task has no Swift; ignore the Swift parts of the common rules.
