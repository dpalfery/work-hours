---
id: tasks/8-store-sync
title: "Task 8: local storage and sync client"
doc-type: plan
status: superseded
component: HoursStore
owner: 'dave'
last-reviewed: 2026-12-31
---

> **Deprecated.** Superseded by the archived plan [`1-initial-scaffold`](../archive/plans/1-initial-scaffold.md). Do not use as current guidance.

# Task 8: local storage and sync client

Folders: `Sources/HoursStore`, `Sources/SyncClient` and their tests. Contract for the service: `docs/sync-api.md`.

**`HoursStore`**: an actor over a SQLite file, using the system `SQLite3` module, WAL mode and file mode 600. Each Mac keeps everything here and works offline.

```swift
public actor HoursStore {
    public init(url: URL, machine: String) throws       // ":memory:" style init for tests is fine too
    // Evidence
    public func replaceEvidence(_ new: [Evidence], kinds: Set<Evidence.Kind>, in interval: DateInterval) throws
    public func evidence(in interval: DateInterval) throws -> [Evidence]
    // Settings, in the user's order
    public func projects() throws -> [ProjectDefinition];  public func saveProjects(_: [ProjectDefinition]) throws
    public func codes() throws -> [TimeCode];              public func saveCodes(_: [TimeCode]) throws
    public func rules() throws -> [Rule];                  public func saveRules(_: [Rule]) throws
    // Review
    public func corrections(in interval: DateInterval) throws -> [Correction]
    public func save(_ correction: Correction) throws;     public func deleteCorrection(_ id: UUID) throws
    public func confirm(_ result: DayResult, at: Date) throws;  public func unconfirm(_ day: DayKey) throws
    public func confirmed(_ day: DayKey) throws -> DayResult?
    // Sync
    public func pendingRecords(limit: Int) throws -> [SyncRecord];  public func markPushed(_ records: [SyncRecord]) throws
    public func apply(_ records: [SyncRecord]) throws
    public func syncState() throws -> SyncState;           public func setSyncState(_: SyncState) throws
    public nonisolated var changes: AsyncStream<Void> { get }   // one per observer; fires after data changes, also from sync
}
```

- `replaceEvidence` makes the stored evidence of those kinds that *this Mac* reported, and that starts in the interval, equal to `new`: add, update, and mark missing items deleted. A second identical call changes nothing and queues nothing.
- Both Macs can report the same ID (commits, calls, notes, files). If a live row differs only in `machine` or `localDetail`, keep it. A row naming a real Mac beats `Evidence.elsewhere`. This Mac may delete a shared row only if the row carries its own name.
- `localDetail` lives in its own table and is never in a `SyncRecord`. Use `Evidence.forSync`.
- Saving a list writes a record only for items that changed, moved or went away. Order is part of the record body.
- A new store starts empty. Stores from older versions keep the rows seeded then (machine `default`, `updatedAt` 1970, not pending) unchanged; an import that touches such a row stores it as a normal pending row, so real edits from the other Mac always win.
- Conflict rule: exactly as the contract. A tie must end the same on both Macs. `updatedAt` for a local edit is always later than the row it replaces, even if the clocks differ.
- Unknown fields or tables from a newer version are kept or skipped, never fatal.
- Schema version in `user_version`, with a place for migrations.

**`SyncClient`**

```swift
public struct SyncClient: Sendable {
    public init(store: HoursStore, server: URL, token: String, session: URLSession = .shared)
    public func sync() async throws -> SyncReport       // pushed, pulled; pull first, then push, in pages
}
public enum SyncError: Error { case unauthorized, unreachable, rejected(String), badAddress }
```

- Accept `https`, or `http` for loopback only. Do not follow redirects to another host: the token would go with them.
- 20-second timeout. A failure part way leaves the store correct, and the next call carries on.
- When `store` in a reply differs from the saved one, reset the cursor and queue everything for push again.
- `TokenStore`: save, read and delete the token in the Keychain (generic password, service `com.dpalfery.workhours.sync`), not available for syncing to iCloud. Tests must not touch the real Keychain; put it behind a protocol.

**Tests.** Two stores with a fake transport for conflicts, ties, deletes, reordering and offline edits. Then the real service: start `server/hours_server.py` with `/usr/bin/python3` on a free port and a temporary database, and sync two stores through it both ways, including a replaced server database. Check the bytes sent never contain a `localDetail`.
