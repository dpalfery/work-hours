---
id: adr/2026-12-31-local-first-two-mac-sync
title: "ADR-2026-12-31: Local-first two-Mac sync"
doc-type: adr
status: current
owner: 'dave'
last-reviewed: 2026-12-31
code-refs:
  - HoursStore
  - SyncClient
api-endpoints: []
decided-by: []
supersedes: []
---
# ADR-2026-12-31: Local-first two-Mac sync

**Status:** Accepted
**Date:** 2026-12-31

## Context

Work happens on two Macs, each with its own local evidence sources
(notes, app usage, browser history, git repositories). The app must work
offline on each Mac and still end up with one consistent set of hours.
Evidence is read-only from local sources, so the only shared state is
what the app itself stores.

## Decision

Each Mac keeps a full local copy in `HoursStore` (SQLite, WAL mode) and
works offline against it. A small relay service (`server/hours_server.py`)
exchanges sync records between the two stores via `SyncClient` (pull
first, then push, in pages). Evidence IDs are stable across Macs: IDs for
evidence both Macs can see (commits, notes, files) deliberately omit the
machine, so the same fact from two Macs is one record, not two.

## Alternatives considered

- **One central database, Macs as thin clients.** A dead service or
  laptop offline means no hours at all. Rejected: local-first is the
  requirement.
- **Peer-to-peer sync between the Macs.** No relay means no sync when one
  Mac is asleep or away, and no single place to hold the token-checked
  contract. Rejected.
- **Machine in every evidence ID.** Each Mac's copy of the same commit or
  note would be a separate record, and the engine would double-count.
  Rejected.

## Consequences

Conflict handling is a first-class part of the store, not an afterthought:
ties must resolve identically on both Macs, and `updatedAt` for a local
edit is always later than the row it replaces. `localDetail` never leaves
a Mac — it lives in its own table and is excluded from sync records.
Changing an ID scheme now would fork every existing store, so ID rules
are stable by design.
