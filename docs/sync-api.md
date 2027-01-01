---
id: sync-api
title: Sync service
doc-type: reference
status: draft
owner: 'dave'
last-reviewed: 2026-12-31
decided-by:
  - adr/2026-12-31-local-first-two-mac-sync
---

# Sync service

Small HTTP service with a SQLite file, reached over Tailscale only. Both Macs keep a full local copy; the service relays changes.

- Listens on `127.0.0.1:8787` by default; `tailscale serve` publishes it. Never bind to a public address by default.
- Every request except health needs `Authorization: Bearer <token>`. The token comes from `HOURS_TOKEN` or `--token-file`. Refuse to start without one.
- Bodies are JSON, times are ISO 8601 UTC with milliseconds.

## Record

```json
{"table": "evidence", "id": "4f…", "updatedAt": "2026-12-22T21:37:00.000Z", "machine": "StudioMac", "deleted": false, "body": {}}
```

`table` is one of `evidence`, `projects`, `codes`, `rules`, `corrections`, `confirmations`, `settings`. `(table, id)` is the key. `body` is null when `deleted` is true.

`settings` holds `workday`, the working hours the engine uses, so both Macs agree. Its body is `{"item": {"days": [...], "from": "08:00", "to": "18:00"}}`. A client whose service does not know `settings` keeps its other records syncing.

`evidence` bodies may hold only `id`, `kind`, `start`, `end`, `project`, `machine` and `app`. The service rejects any other key with 422, so titles and file names cannot leak by accident.

## Calls

| Call | Result |
|---|---|
| `GET /v1/health` | `{"ok": true}` (no token needed) |
| `POST /v1/push` `{"records": [...]}` (max 2000 records, 8 MB) | `{"accepted": n, "ignored": n, "seq": n}` |
| `GET /v1/pull?since=<seq>&limit=<n>` (default and max 2000) | `{"records": [...], "seq": n, "more": false, "store": "<id>"}` |

- The newest `updatedAt` wins; on a tie the larger `machine` name wins, so both Macs agree. An older or identical record counts as ignored, so repeating a push changes nothing.
- Each accepted record gets the next `seq`. `pull` returns records with a higher `seq`, in order. A record changed twice appears once, at its latest `seq`.
- A push is all or nothing.
- `store` is a random ID made when the database is created, also returned by push. If it changes, the client sets its cursor back to 0 and pushes everything again.
- Errors: `{"error": "text"}` with 400, 401, 404, 413 or 422.
