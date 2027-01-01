---
id: rules/privacy-and-read-only-readers
title: Privacy and read-only readers
doc-type: rule
status: current
owner: 'dave'
last-reviewed: 2026-12-31
---

# Privacy and read-only readers

`localDetail` may hold a short human-readable hint. Nothing else may hold
titles, prompt text or transcript text — not in evidence, not in sync
records, not in warnings, not in logs, not in test fixtures with real
names.

Readers are strictly read-only. Copy a live SQLite database (with `-wal`
and `-shm`) to a temporary folder before opening it, and delete the copy
afterwards. The upstream `SQLiteReader` package does this. Do not open a live
database directly.
