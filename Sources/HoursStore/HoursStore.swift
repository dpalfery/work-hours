import Foundation
import HoursCore

private struct OrderedBody<T: Codable>: Codable {
    var order: Int
    var item: T
}

private struct ItemBody<T: Codable>: Codable {
    var item: T
}

private struct StoredRecord {
    let table: String
    let id: String
    let updatedMs: Int64
    let machine: String
    let deleted: Bool
    let pending: Bool
    let body: String?
}

private final class ChangeBroadcaster: @unchecked Sendable {
    private let lock = NSLock()
    private var nextID: UInt64 = 0
    private var continuations: [UInt64: AsyncStream<Void>.Continuation] = [:]

    func stream() -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        lock.lock()
        let id = nextID
        nextID += 1
        continuations[id] = continuation
        lock.unlock()
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            self.lock.lock()
            self.continuations.removeValue(forKey: id)
            self.lock.unlock()
        }
        return stream
    }

    func send() {
        lock.lock()
        let values = Array(continuations.values)
        lock.unlock()
        for continuation in values { continuation.yield(()) }
    }
}

/// Local SQLite storage and the outbox for sync. One actor serializes all access.
public actor HoursStore {
    private static let schemaVersion = 1

    private let machine: String
    private let database: SQLiteDatabase
    private let broadcaster = ChangeBroadcaster()

    public init(url: URL, machine: String) throws {
        self.machine = machine
        self.database = try SQLiteDatabase(url: url)
        try Self.migrate(self.database)
        self.database.secureFiles(at: url, isMemory: url.isMemoryDatabase)
    }

    /// Opens an existing store without creating, migrating or writing anything.
    public init(readOnlyURL url: URL) throws {
        self.machine = "hoursctl"
        self.database = try SQLiteDatabase(url: url, readOnly: true)
    }

    /// A fresh stream per observer, fired after local or synced data changes.
    public nonisolated var changes: AsyncStream<Void> { broadcaster.stream() }

    // MARK: - Schema

    private static func createKnownTables(_ db: SQLiteDatabase) throws {
        try db.execute("""
            CREATE TABLE IF NOT EXISTS records (
                tbl TEXT NOT NULL,
                id TEXT NOT NULL,
                updated_ms INTEGER NOT NULL,
                machine TEXT NOT NULL,
                deleted INTEGER NOT NULL DEFAULT 0,
                pending INTEGER NOT NULL DEFAULT 0,
                body TEXT,
                PRIMARY KEY (tbl, id)
            )
            """)
        try db.execute("""
            CREATE INDEX IF NOT EXISTS records_pending_idx
            ON records(pending, updated_ms, tbl, id)
            """)
        try db.execute("""
            CREATE INDEX IF NOT EXISTS records_evidence_start_idx
            ON records(json_extract(body, '$.start')) WHERE tbl = 'evidence' AND deleted = 0
            """)
        try db.execute("""
            CREATE TABLE IF NOT EXISTS evidence_local (
                id TEXT PRIMARY KEY,
                detail TEXT NOT NULL
            )
            """)
        try db.execute("""
            CREATE TABLE IF NOT EXISTS meta (
                key TEXT PRIMARY KEY,
                value TEXT NOT NULL
            )
            """)
    }

    private static func migrate(_ db: SQLiteDatabase) throws {
        var version = Int(try db.scalarInt("PRAGMA user_version"))
        if version == 0 {
            try db.transaction {
                try createKnownTables(db)
                try db.execute("PRAGMA user_version = \(schemaVersion)")
            }
            version = schemaVersion
        } else if version > schemaVersion {
            // Keep unknown tables and columns from a newer version, but make sure the tables
            // this version needs are present.
            try createKnownTables(db)
        }
        if version > 0, version < schemaVersion {
            // Future migrations go here, one transaction per version.
        }
    }

    // MARK: - JSON helpers

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(SyncTime.string(SyncTime.milliseconds(date)))
        }
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let text = try container.decode(String.self)
            guard let milliseconds = SyncTime.parse(text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid date")
            }
            return SyncTime.date(milliseconds)
        }
        return decoder
    }

    private static func encode<T: Encodable>(_ value: T) throws -> String {
        let data = try encoder().encode(value)
        guard let text = String(data: data, encoding: .utf8) else {
            throw StoreError("Could not encode a record")
        }
        return text
    }

    private static func decode<T: Decodable>(_ type: T.Type, from text: String?) -> T? {
        guard let text, let data = text.data(using: .utf8) else { return nil }
        return try? decoder().decode(type, from: data)
    }

    private static func encodeJSON(_ value: JSONValue) throws -> String {
        let data = try JSONEncoder().encode(value)
        guard let text = String(data: data, encoding: .utf8) else {
            throw StoreError("Could not encode a record body")
        }
        return text
    }

    private static func decodeJSON(_ text: String?) -> JSONValue? {
        guard let text, let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: data)
    }

    private static func insertRecord(_ db: SQLiteDatabase, table: String, id: String, updatedMs: Int64,
                                     machine: String, deleted: Bool, pending: Bool, body: String?) throws {
        try db.execute("""
            INSERT INTO records(tbl, id, updated_ms, machine, deleted, pending, body)
            VALUES(?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(tbl, id) DO UPDATE SET
                updated_ms = excluded.updated_ms,
                machine = excluded.machine,
                deleted = excluded.deleted,
                pending = excluded.pending,
                body = excluded.body
            """, [.text(table), .text(id), .int(updatedMs), .text(machine),
                  .int(deleted ? 1 : 0), .int(pending ? 1 : 0), body.map { .text($0) } ?? .null])
    }

    // MARK: - Evidence

    private static func normalized(_ evidence: Evidence, keepDetail: Bool = false) -> Evidence {
        Evidence(id: evidence.id, kind: evidence.kind, start: SyncTime.normalize(evidence.start),
                 end: SyncTime.normalize(evidence.end), project: evidence.project,
                 machine: evidence.machine, app: evidence.app,
                 localDetail: keepDetail ? evidence.localDetail : nil)
    }

    private static func sameFacts(_ a: Evidence, _ b: Evidence) -> Bool {
        a.id == b.id && a.kind == b.kind && a.start == b.start && a.end == b.end
            && a.project == b.project && a.app == b.app
    }

    /// Both Macs can report the same item with different facts, such as another project name. The Mac that
    /// owns the row decides; if nobody does, a fixed order picks, so the two never overwrite each other in turn.
    private func keepsExisting(_ existing: Evidence, over candidate: Evidence) -> Bool {
        if existing.machine == candidate.machine, existing.machine != Evidence.elsewhere { return false }
        if existing.machine == machine { return candidate.machine == Evidence.elsewhere }
        if existing.machine != Evidence.elsewhere { return true }
        guard candidate.machine == Evidence.elsewhere else { return false }
        func rank(_ item: Evidence) -> (Int, Date, String) {
            let project = item.project ?? ""
            return (project.isEmpty ? 0 : project.hasPrefix("repo:") ? 1 : 2, item.end, project)
        }
        return rank(existing) >= rank(candidate)
    }

    private static func mergedMachine(sameFacts: Bool, existing: String, candidate: String) -> String {
        if sameFacts {
            if existing == Evidence.elsewhere, candidate != Evidence.elsewhere { return candidate }
            return existing
        }
        if existing != Evidence.elsewhere, candidate == Evidence.elsewhere { return existing }
        return candidate
    }

    private func nextTimestamp(over old: Int64?) -> Int64 {
        Self.nextTimestamp(desired: SyncTime.milliseconds(Date()), over: old)
    }

    private static func nextTimestamp(desired: Int64, over old: Int64?) -> Int64 {
        guard let old else { return desired }
        return max(desired, old + 1)
    }

    private func allRecords(_ table: String) throws -> [StoredRecord] {
        let rows = try database.query("""
            SELECT tbl, id, updated_ms, machine, deleted, pending, body
            FROM records WHERE tbl = ? ORDER BY id ASC
            """, [.text(table)])
        return rows.compactMap(Self.storedRecord)
    }

    private func record(_ table: String, id: String) throws -> StoredRecord? {
        let rows = try database.query("""
            SELECT tbl, id, updated_ms, machine, deleted, pending, body
            FROM records WHERE tbl = ? AND id = ?
            """, [.text(table), .text(id)])
        return rows.first.flatMap(Self.storedRecord)
    }

    private static func storedRecord(_ row: [SQLValue]) -> StoredRecord? {
        guard row.count == 7, case .text(let table) = row[0], case .text(let id) = row[1],
              case .int(let updated) = row[2], case .text(let machine) = row[3],
              case .int(let deleted) = row[4], case .int(let pending) = row[5] else { return nil }
        let body: String?
        if case .text(let text) = row[6] { body = text } else { body = nil }
        return StoredRecord(table: table, id: id, updatedMs: updated, machine: machine,
                            deleted: deleted != 0, pending: pending != 0, body: body)
    }

    /// Live evidence rows that start before `end` and finish at or after `start`.
    private func evidenceRows(from start: Date, to end: Date) throws -> [StoredRecord] {
        let rows = try database.query("""
            SELECT tbl, id, updated_ms, machine, deleted, pending, body FROM records
            WHERE tbl = 'evidence' AND deleted = 0
              AND json_extract(body, '$.start') <= ? AND json_extract(body, '$.end') >= ?
            """, [.text(SyncTime.string(SyncTime.milliseconds(end))),
                  .text(SyncTime.string(SyncTime.milliseconds(start)))])
        return rows.compactMap(Self.storedRecord)
    }

    /// The end is not included: an item starting at midnight belongs to the next day only.
    private static func starts(_ evidence: Evidence, in interval: DateInterval) -> Bool {
        evidence.start >= interval.start && evidence.start < interval.end
    }

    private func localDetailMap() throws -> [String: String] {
        let rows = try database.query("SELECT id, detail FROM evidence_local")
        var map: [String: String] = [:]
        for row in rows {
            if row.count == 2, case .text(let id) = row[0], case .text(let detail) = row[1] {
                map[id] = detail
            }
        }
        return map
    }

    private func setLocalDetail(_ detail: String?, for id: String) throws {
        if let detail {
            try database.execute("INSERT OR REPLACE INTO evidence_local(id, detail) VALUES(?, ?)",
                                 [.text(id), .text(detail)])
        } else {
            try database.execute("DELETE FROM evidence_local WHERE id = ?", [.text(id)])
        }
    }

    private func decodeEvidence(_ row: StoredRecord) -> Evidence? {
        guard let value = Self.decode(Evidence.self, from: row.body) else { return nil }
        return Self.normalized(value)
    }

    /// Makes this Mac's stored evidence of these kinds in the interval equal to `new`. With
    /// `keepingMissing`, items absent from `new` stay, for when a reader failed.
    public func replaceEvidence(_ new: [Evidence], kinds: Set<Evidence.Kind>, in interval: DateInterval,
                                keepingMissing: Bool = false) throws {
        var changed = false
        try database.transaction {
            var rows = try evidenceRows(from: interval.start, to: interval.end)
            let found = Set(rows.map(\.id))
            for id in Set(new.map(\.id)).subtracting(found) {
                if let row = try record("evidence", id: id) { rows.append(row) }
            }
            var metaByID: [String: StoredRecord] = [:]
            for row in rows { metaByID[row.id] = row }
            var liveByID: [String: Evidence] = [:]
            for row in rows where !row.deleted {
                if let evidence = decodeEvidence(row) { liveByID[row.id] = evidence }
            }
            let details = try localDetailMap()

            var candidates: [String: Evidence] = [:]
            for raw in new where kinds.contains(raw.kind) && Self.starts(raw, in: interval) {
                let candidate = Self.normalized(raw, keepDetail: true)
                if let existing = candidates[candidate.id] {
                    let same = Self.sameFacts(existing, candidate)
                    let chosen = Self.mergedMachine(sameFacts: same, existing: existing.machine,
                                                    candidate: candidate.machine)
                    if same {
                        candidates[candidate.id] = Evidence(id: existing.id, kind: existing.kind,
                                                            start: existing.start, end: existing.end,
                                                            project: existing.project, machine: chosen,
                                                            app: existing.app,
                                                            localDetail: candidate.localDetail)
                    } else {
                        candidates[candidate.id] = Evidence(id: candidate.id, kind: candidate.kind,
                                                            start: candidate.start, end: candidate.end,
                                                            project: candidate.project, machine: chosen,
                                                            app: candidate.app,
                                                            localDetail: candidate.localDetail)
                    }
                } else {
                    candidates[candidate.id] = candidate
                }
            }

            for candidate in candidates.values.sorted(by: { $0.id < $1.id }) {
                let id = candidate.id
                if let existing = liveByID[id] {
                    let same = Self.sameFacts(existing, candidate) || keepsExisting(existing, over: candidate)
                    let chosenMachine = Self.mergedMachine(sameFacts: same, existing: existing.machine,
                                                           candidate: candidate.machine)
                    let merged = Evidence(id: id,
                                          kind: same ? existing.kind : candidate.kind,
                                          start: same ? existing.start : candidate.start,
                                          end: same ? existing.end : candidate.end,
                                          project: same ? existing.project : candidate.project,
                                          machine: chosenMachine,
                                          app: same ? existing.app : candidate.app)
                    let syncChanged = !same || chosenMachine != existing.machine
                    if syncChanged {
                        let meta = metaByID[id]
                        let updated = nextTimestamp(over: meta?.updatedMs)
                        let body = try Self.encode(merged.forSync)
                        try Self.insertRecord(database, table: "evidence", id: id, updatedMs: updated,
                                              machine: machine, deleted: false, pending: true, body: body)
                        changed = true
                    }
                    if details[id] != candidate.localDetail {
                        try setLocalDetail(candidate.localDetail, for: id)
                        changed = true
                    }
                } else if let old = metaByID[id] {
                    let updated = nextTimestamp(over: old.updatedMs)
                    let body = try Self.encode(candidate.forSync)
                    try Self.insertRecord(database, table: "evidence", id: id, updatedMs: updated,
                                          machine: machine, deleted: false, pending: true, body: body)
                    try setLocalDetail(candidate.localDetail, for: id)
                    changed = true
                } else {
                    let updated = nextTimestamp(over: nil)
                    let body = try Self.encode(candidate.forSync)
                    try Self.insertRecord(database, table: "evidence", id: id, updatedMs: updated,
                                          machine: machine, deleted: false, pending: true, body: body)
                    try setLocalDetail(candidate.localDetail, for: id)
                    changed = true
                }
            }

            for (id, existing) in liveByID where candidates[id] == nil && !keepingMissing {
                guard kinds.contains(existing.kind), Self.starts(existing, in: interval),
                      existing.machine == machine, let meta = metaByID[id] else { continue }
                let updated = nextTimestamp(over: meta.updatedMs)
                try Self.insertRecord(database, table: "evidence", id: id, updatedMs: updated,
                                      machine: machine, deleted: true, pending: true, body: nil)
                try setLocalDetail(nil, for: id)
                changed = true
            }
        }
        if changed { broadcaster.send() }
    }

    public func evidence(in interval: DateInterval) throws -> [Evidence] {
        let rows = try evidenceRows(from: interval.start, to: interval.end)
        let details = try localDetailMap()
        var result: [Evidence] = []
        for row in rows {
            guard let evidence = decodeEvidence(row) else { continue }
            let overlaps = evidence.start <= interval.end && evidence.end >= interval.start
            guard overlaps else { continue }
            let full = Evidence(id: evidence.id, kind: evidence.kind, start: evidence.start,
                                end: evidence.end, project: evidence.project, machine: evidence.machine,
                                app: evidence.app, localDetail: details[evidence.id])
            result.append(full)
        }
        return result.sorted { a, b in
            if a.start != b.start { return a.start < b.start }
            if a.end != b.end { return a.end < b.end }
            if a.kind != b.kind { return a.kind.rawValue < b.kind.rawValue }
            return a.id < b.id
        }
    }

    // MARK: - Settings

    /// Rows seeded by an older version have no real machine and were never sent to the outbox.
    private static func isLegacySeeded(_ row: StoredRecord?) -> Bool {
        guard let row else { return false }
        return (row.machine == "default" || row.machine == "defaults")
            && row.updatedMs == 0 && !row.pending && !row.deleted
    }

    private func loadList<T: Codable>(_ table: String, as type: T.Type) throws -> [T] {
        let rows = try allRecords(table).filter { !$0.deleted }
        var items: [(order: Int, id: String, item: T)] = []
        for row in rows {
            guard let body = Self.decode(OrderedBody<T>.self, from: row.body) else { continue }
            items.append((body.order, row.id, body.item))
        }
        items.sort { a, b in
            if a.order != b.order { return a.order < b.order }
            return a.id < b.id
        }
        return items.map(\.item)
    }

    private func saveList<T: Codable & Equatable>(_ table: String, _ items: [T], basedOn base: [T]?,
                                                  id: (T) -> String) throws {
        let changed = try database.transaction { try writeList(table, items, basedOn: base, id: id) }
        if changed { broadcaster.send() }
    }

    /// The list to store when `edited` was made from `base` but `current` is stored by now, for example
    /// because the other Mac's changes arrived while a form was open. The user's own changes win.
    static func merge<T: Equatable>(_ edited: [T], base: [T], current: [T], id: (T) -> String) -> [T] {
        let baseByID = Dictionary(base.map { (id($0), $0) }, uniquingKeysWith: { first, _ in first })
        let currentByID = Dictionary(current.map { (id($0), $0) }, uniquingKeysWith: { first, _ in first })
        var items: [String: T] = [:]
        for item in edited {
            let key = id(item)
            items[key] = baseByID[key] == item ? currentByID[key] : item
        }
        let editedIDs = edited.map(id), baseIDs = base.map(id), currentIDs = current.map(id)
        let inEdited = Set(editedIDs)
        for (key, item) in currentByID where baseByID[key] == nil && !inEdited.contains(key) { items[key] = item }

        // The stored order holds unless the user moved something.
        let moved = editedIDs.filter { baseByID[$0] != nil } != baseIDs.filter { inEdited.contains($0) }
        let (first, second) = moved ? (editedIDs, currentIDs) : (currentIDs, editedIDs)
        var order = first.filter { items[$0] != nil }
        var previous: String?
        for key in second where items[key] != nil {
            if !order.contains(key) {
                let after = previous.flatMap { order.firstIndex(of: $0) }
                order.insert(key, at: after.map { $0 + 1 } ?? 0)
            }
            previous = key
        }
        return order.compactMap { items[$0] }
    }

    /// Call inside a transaction. Returns whether anything changed.
    private func writeList<T: Codable & Equatable>(_ table: String, _ edited: [T], basedOn base: [T]?,
                                                   id: (T) -> String,
                                                   rewritingSeeded: Set<String> = []) throws -> Bool {
        var changed = false
        do {
            let items = try base.map { Self.merge(edited, base: $0, current: try loadList(table, as: T.self), id: id) }
                ?? edited
            let rows = try allRecords(table)
            var meta: [String: StoredRecord] = [:]
            for row in rows { meta[row.id] = row }
            var live: [String: (order: Int, item: T)] = [:]
            for row in rows where !row.deleted {
                if let body = Self.decode(OrderedBody<T>.self, from: row.body) {
                    live[row.id] = (body.order, body.item)
                }
            }
            var kept = Set<String>()
            for (index, item) in items.enumerated() {
                let itemID = id(item)
                kept.insert(itemID)
                if let old = live[itemID], old.order == index, old.item == item,
                   !(rewritingSeeded.contains(itemID) && Self.isLegacySeeded(meta[itemID])) { continue }
                let updated = nextTimestamp(over: meta[itemID]?.updatedMs)
                let body = try Self.encode(OrderedBody(order: index, item: item))
                try Self.insertRecord(database, table: table, id: itemID, updatedMs: updated,
                                      machine: machine, deleted: false, pending: true, body: body)
                changed = true
            }
            for (itemID, _) in live where !kept.contains(itemID) {
                let updated = nextTimestamp(over: meta[itemID]?.updatedMs)
                try Self.insertRecord(database, table: table, id: itemID, updatedMs: updated,
                                      machine: machine, deleted: true, pending: true, body: nil)
                changed = true
            }
        }
        return changed
    }

    public func projects() throws -> [ProjectDefinition] {
        try loadList("projects", as: ProjectDefinition.self)
    }

    /// Saves the whole list. With `base`, the list the edit started from, changes stored since then are kept.
    public func saveProjects(_ items: [ProjectDefinition], basedOn base: [ProjectDefinition]? = nil) throws {
        try saveList("projects", items, basedOn: base, id: \.name)
    }

    /// Saves projects after some were renamed (old name to new), and moves the rules and codes that name them.
    public func saveProjects(_ items: [ProjectDefinition], basedOn base: [ProjectDefinition]? = nil,
                             renaming names: [String: String]) throws {
        let changed = try database.transaction { () -> Bool in
            var changed = try writeList("projects", items, basedOn: base, id: \.name)
            let rules = try loadList("rules", as: Rule.self).map { rule in
                var copy = rule
                copy.match.projects = copy.match.projects.map { names[$0] ?? $0 }
                return copy
            }
            if try writeList("rules", rules, basedOn: nil, id: \.id.uuidString) { changed = true }
            let codes = try loadList("codes", as: TimeCode.self).map { code in
                var copy = code
                copy.projects = copy.projects.map { names[$0] ?? $0 }
                return copy
            }
            if try writeList("codes", codes, basedOn: nil, id: \.code) { changed = true }
            return changed
        }
        if changed { broadcaster.send() }
    }

    /// Saves projects and codes in one transaction, for adding a client and its code together.
    public func saveProjectsAndCodes(_ projects: [ProjectDefinition], _ codes: [TimeCode],
                                     basedOn baseProjects: [ProjectDefinition]? = nil,
                                     basedOnCodes baseCodes: [TimeCode]? = nil) throws {
        let changed = try database.transaction { () -> Bool in
            var changed = try writeList("projects", projects, basedOn: baseProjects, id: \.name)
            if try writeList("codes", codes, basedOn: baseCodes, id: \.code) { changed = true }
            return changed
        }
        if changed { broadcaster.send() }
    }

    /// Imports a setup file: adds new items, replaces matching ones, and never deletes.
    /// Rules that are new go before existing ones in file order. Everything is one transaction.
    public func importSetup(_ setup: SetupFile) throws {
        let changed = try database.transaction { () -> Bool in
            var changed = false
            if let projects = setup.projects {
                let current = try loadList("projects", as: ProjectDefinition.self)
                let target = Self.mergedImport(current: current, incoming: projects, id: \.name)
                let touched = Set(projects.map(\.name))
                if try writeList("projects", target, basedOn: nil, id: \.name, rewritingSeeded: touched) {
                    changed = true
                }
            }
            if let codes = setup.codes {
                let current = try loadList("codes", as: TimeCode.self)
                let target = Self.mergedImport(current: current, incoming: codes, id: \.code)
                let touched = Set(codes.map(\.code))
                if try writeList("codes", target, basedOn: nil, id: \.code, rewritingSeeded: touched) {
                    changed = true
                }
            }
            if let rules = setup.rules {
                let current = try loadList("rules", as: Rule.self)
                let target = Self.mergedRulesForImport(current: current, incoming: rules)
                let touched = Set(rules.map { $0.id.uuidString })
                if try writeList("rules", target, basedOn: nil, id: \.id.uuidString, rewritingSeeded: touched) {
                    changed = true
                }
            }
            if let workday = setup.sources?.workday {
                if try writeWorkday(workday) { changed = true }
            }
            return changed
        }
        if changed { broadcaster.send() }
    }

    public func applySetup(_ setup: SetupFile) throws {
        try importSetup(setup)
    }

    static func mergedImport<T>(current: [T], incoming: [T], id: (T) -> String) -> [T] {
        var incomingByID: [String: T] = [:]
        for item in incoming where incomingByID[id(item)] == nil { incomingByID[id(item)] = item }
        var seen = Set<String>()
        var result: [T] = []
        for item in current {
            let key = id(item)
            seen.insert(key)
            result.append(incomingByID[key] ?? item)
        }
        for item in incoming {
            let key = id(item)
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(item)
        }
        return result
    }

    static func mergedRulesForImport(current: [Rule], incoming: [Rule]) -> [Rule] {
        var incomingByID: [UUID: Rule] = [:]
        for rule in incoming where incomingByID[rule.id] == nil { incomingByID[rule.id] = rule }
        let existingIDs = Set(current.map(\.id))
        var new: [Rule] = []
        var seen = Set<UUID>()
        for rule in incoming where !existingIDs.contains(rule.id) {
            guard seen.insert(rule.id).inserted else { continue }
            new.append(rule)
        }
        let updated = current.map { incomingByID[$0.id] ?? $0 }
        return new + updated
    }

    public func codes() throws -> [TimeCode] {
        try loadList("codes", as: TimeCode.self)
    }

    public func saveCodes(_ items: [TimeCode], basedOn base: [TimeCode]? = nil) throws {
        try saveList("codes", items, basedOn: base, id: \.code)
    }

    /// Saves codes after `old` was renamed to `new`, and moves the rules and corrections that use it.
    /// Confirmed days keep the code they were confirmed with.
    public func saveCodes(_ items: [TimeCode], basedOn base: [TimeCode]? = nil,
                          renaming old: String, to new: String) throws {
        let changed = try database.transaction { () -> Bool in
            var changed = try writeList("codes", items, basedOn: base, id: \.code)
            let rules = try loadList("rules", as: Rule.self).map { rule in
                var copy = rule
                for index in copy.assign.indices where copy.assign[index].code == old { copy.assign[index].code = new }
                return copy
            }
            if try writeList("rules", rules, basedOn: nil, id: \.id.uuidString) { changed = true }
            for row in try allRecords("corrections") where !row.deleted {
                guard var correction = Self.decode(ItemBody<Correction>.self, from: row.body)?.item,
                      correction.code == old else { continue }
                correction.code = new
                try Self.insertRecord(database, table: "corrections", id: row.id,
                                      updatedMs: nextTimestamp(over: row.updatedMs), machine: machine,
                                      deleted: false, pending: true, body: try Self.encode(ItemBody(item: correction)))
                changed = true
            }
            return changed
        }
        if changed { broadcaster.send() }
    }

    public func rules() throws -> [Rule] {
        try loadList("rules", as: Rule.self)
    }

    public func saveRules(_ items: [Rule], basedOn base: [Rule]? = nil) throws {
        try saveList("rules", items, basedOn: base, id: \.id.uuidString)
    }

    // MARK: - Workday and per-Mac sources

    private static let workdayID = "workday"

    /// The working hours synced from this or another Mac. A store without one uses the default.
    public func workday() throws -> Workday {
        let record = try record("settings", id: Self.workdayID)
        guard let record, !record.deleted,
              let body = Self.decode(ItemBody<Workday>.self, from: record.body) else {
            return .default
        }
        return body.item
    }

    /// Call inside a transaction. Returns whether anything changed.
    private func writeWorkday(_ workday: Workday) throws -> Bool {
        let existing = try record("settings", id: Self.workdayID)
        if let existing, !existing.deleted,
           Self.decode(ItemBody<Workday>.self, from: existing.body)?.item == workday {
            return false
        }
        let updated = nextTimestamp(over: existing?.updatedMs)
        let body = try Self.encode(ItemBody(item: workday))
        try Self.insertRecord(database, table: "settings", id: Self.workdayID, updatedMs: updated,
                              machine: machine, deleted: false, pending: true, body: body)
        return true
    }

    public func saveWorkday(_ workday: Workday) throws {
        let changed = try database.transaction { try writeWorkday(workday) }
        if changed { broadcaster.send() }
    }

    private static let sourcesKey = "sources"

    /// This Mac's `sources` settings, without the synced workday. Never synced.
    public func sourcesConfig() throws -> SourcesConfig {
        guard let text = try database.scalarText("SELECT value FROM meta WHERE key = ?", [.text(Self.sourcesKey)]),
              let data = text.data(using: .utf8) else {
            return SourcesConfig()
        }
        return (try? JSONDecoder().decode(SourcesConfig.self, from: data))?.perMac ?? SourcesConfig()
    }

    public func saveSourcesConfig(_ config: SourcesConfig) throws {
        let perMac = config.perMac
        let data = try JSONEncoder().encode(perMac)
        guard let text = String(data: data, encoding: .utf8) else {
            throw StoreError("Could not encode the source settings")
        }
        let existing = try database.scalarText("SELECT value FROM meta WHERE key = ?", [.text(Self.sourcesKey)])
        guard existing != text else { return }
        try database.execute("INSERT OR REPLACE INTO meta(key, value) VALUES(?, ?)",
                             [.text(Self.sourcesKey), .text(text)])
        broadcaster.send()
    }

    // MARK: - Corrections and confirmations

    private static func normalized(_ correction: Correction) -> Correction {
        Correction(id: correction.id, start: SyncTime.normalize(correction.start),
                   end: SyncTime.normalize(correction.end), code: correction.code)
    }

    public func corrections(in interval: DateInterval) throws -> [Correction] {
        let rows = try allRecords("corrections").filter { !$0.deleted }
        var result: [Correction] = []
        for row in rows {
            guard let body = Self.decode(ItemBody<Correction>.self, from: row.body) else { continue }
            let correction = body.item
            guard correction.start <= interval.end, correction.end >= interval.start else { continue }
            result.append(correction)
        }
        return result.sorted { a, b in
            if a.start != b.start { return a.start < b.start }
            if a.end != b.end { return a.end < b.end }
            return a.id.uuidString < b.id.uuidString
        }
    }

    public func save(_ correction: Correction) throws {
        let stored = Self.normalized(correction)
        let id = stored.id.uuidString
        var changed = false
        try database.transaction {
            let rows = try allRecords("corrections").filter { $0.id == id }
            let old = rows.first
            let same = old.map { !$0.deleted && Self.decode(ItemBody<Correction>.self, from: $0.body)?.item == stored } ?? false
            if same { return }
            let updated = nextTimestamp(over: old?.updatedMs)
            let body = try Self.encode(ItemBody(item: stored))
            try Self.insertRecord(database, table: "corrections", id: id, updatedMs: updated,
                                  machine: machine, deleted: false, pending: true, body: body)
            changed = true
        }
        if changed { broadcaster.send() }
    }

    public func deleteCorrection(_ id: UUID) throws {
        let key = id.uuidString
        var changed = false
        try database.transaction {
            let rows = try allRecords("corrections").filter { $0.id == key }
            guard let old = rows.first, !old.deleted else { return }
            let updated = nextTimestamp(over: old.updatedMs)
            try Self.insertRecord(database, table: "corrections", id: key, updatedMs: updated,
                                  machine: machine, deleted: true, pending: true, body: nil)
            changed = true
        }
        if changed { broadcaster.send() }
    }

    public func confirm(_ result: DayResult, at: Date) throws {
        let atMs = SyncTime.milliseconds(at)
        var stored = result
        stored.confirmedAt = SyncTime.date(atMs)
        let id = result.day.description
        var changed = false
        try database.transaction {
            let rows = try allRecords("confirmations").filter { $0.id == id }
            let old = rows.first
            let same = old.map { !$0.deleted && Self.decode(ItemBody<DayResult>.self, from: $0.body)?.item == stored } ?? false
            if same { return }
            let updated = Self.nextTimestamp(desired: atMs, over: old?.updatedMs)
            let body = try Self.encode(ItemBody(item: stored))
            try Self.insertRecord(database, table: "confirmations", id: id, updatedMs: updated,
                                  machine: machine, deleted: false, pending: true, body: body)
            changed = true
        }
        if changed { broadcaster.send() }
    }

    public func unconfirm(_ day: DayKey) throws {
        var changed = false
        try database.transaction {
            let rows = try allRecords("confirmations").filter { $0.id == day.description }
            guard let old = rows.first, !old.deleted else { return }
            let updated = nextTimestamp(over: old.updatedMs)
            try Self.insertRecord(database, table: "confirmations", id: day.description, updatedMs: updated,
                                  machine: machine, deleted: true, pending: true, body: nil)
            changed = true
        }
        if changed { broadcaster.send() }
    }

    public func confirmed(_ day: DayKey) throws -> DayResult? {
        let rows = try allRecords("confirmations").filter { $0.id == day.description && !$0.deleted }
        guard let row = rows.first else { return nil }
        return Self.decode(ItemBody<DayResult>.self, from: row.body)?.item
    }

    // MARK: - Sync queue

    public func pendingRecords(limit: Int) throws -> [SyncRecord] {
        guard limit > 0 else { return [] }
        let placeholders = Array(repeating: "?", count: SyncRecord.tables.count).joined(separator: ", ")
        let rows = try database.query("""
            SELECT tbl, id, updated_ms, machine, deleted, pending, body
            FROM records WHERE pending = 1 AND tbl IN (\(placeholders))
            ORDER BY updated_ms ASC, tbl ASC, id ASC LIMIT ?
            """, SyncRecord.tables.sorted().map { .text($0) } + [.int(Int64(limit))])
        var records: [SyncRecord] = []
        for row in rows {
            guard records.count < limit, row.count == 7,
                  case .text(let table) = row[0], case .text(let id) = row[1],
                  case .int(let updated) = row[2], case .text(let machine) = row[3],
                  case .int(let deletedValue) = row[4] else { continue }
            let deleted = deletedValue != 0
            let body: JSONValue?
            if deleted {
                body = nil
            } else {
                guard case .text(let text) = row[6], let parsed = Self.decodeJSON(text) else { continue }
                body = parsed
            }
            records.append(SyncRecord(table: table, id: id, updatedAt: SyncTime.date(updated),
                                      machine: machine, deleted: deleted, body: body))
        }
        return records
    }

    public func markPushed(_ records: [SyncRecord]) throws {
        guard !records.isEmpty else { return }
        try database.transaction {
            for record in records {
                let updated = SyncTime.milliseconds(record.updatedAt)
                try database.execute("""
                    UPDATE records SET pending = 0
                    WHERE tbl = ? AND id = ? AND updated_ms = ? AND machine = ? AND pending = 1
                    """, [.text(record.table), .text(record.id), .int(updated),
                          .text(record.machine)])
            }
        }
    }

    public func apply(_ records: [SyncRecord]) throws {
        var changed = false
        try database.transaction {
            for record in records {
                guard SyncRecord.tables.contains(record.table) else { continue }
                let existing = try self.record(record.table, id: record.id)
                let incomingMs = SyncTime.milliseconds(record.updatedAt)
                if let existing {
                    if incomingMs < existing.updatedMs { continue }
                    if incomingMs == existing.updatedMs, record.machine <= existing.machine { continue }
                }
                let body: String?
                if record.deleted {
                    body = nil
                } else {
                    guard let incomingBody = record.body, let stored = try validate(record, body: incomingBody) else {
                        continue
                    }
                    body = stored
                }
                try Self.insertRecord(database, table: record.table, id: record.id, updatedMs: incomingMs,
                                      machine: record.machine, deleted: record.deleted, pending: false,
                                      body: body)
                if record.table == "evidence", record.deleted {
                    try setLocalDetail(nil, for: record.id)
                }
                changed = true
            }
        }
        if changed { broadcaster.send() }
    }

    private func validate(_ record: SyncRecord, body incoming: JSONValue) throws -> String? {
        switch record.table {
        case "evidence":
            guard case .object = incoming else { return nil }
            let data = try JSONEncoder().encode(incoming)
            guard let evidence = try? Self.decoder().decode(Evidence.self, from: data),
                  evidence.id == record.id else { return nil }
            let clean = Evidence(id: evidence.id, kind: evidence.kind, start: evidence.start,
                                 end: evidence.end, project: evidence.project, machine: evidence.machine,
                                 app: evidence.app)
            let normalized = Self.normalized(clean)
            return try Self.encode(normalized.forSync)
        case "projects":
            return Self.decode(OrderedBody<ProjectDefinition>.self, from: try Self.encodeJSON(incoming))?.item.name != record.id
                ? nil : try Self.encodeJSON(incoming)
        case "codes":
            return Self.decode(OrderedBody<TimeCode>.self, from: try Self.encodeJSON(incoming))?.item.code != record.id
                ? nil : try Self.encodeJSON(incoming)
        case "rules":
            return Self.decode(OrderedBody<Rule>.self, from: try Self.encodeJSON(incoming))?.item.id.uuidString != record.id
                ? nil : try Self.encodeJSON(incoming)
        case "corrections":
            guard let decoded = Self.decode(ItemBody<Correction>.self, from: try Self.encodeJSON(incoming)),
                  decoded.item.id.uuidString == record.id else { return nil }
            return try Self.encodeJSON(incoming)
        case "confirmations":
            guard let decoded = Self.decode(ItemBody<DayResult>.self, from: try Self.encodeJSON(incoming)),
                  decoded.item.day.description == record.id else { return nil }
            return try Self.encodeJSON(incoming)
        case "settings":
            guard record.id == Self.workdayID,
                  let workday = Self.decode(ItemBody<Workday>.self, from: try Self.encodeJSON(incoming))?.item,
                  SourcesValidation.problems(in: SourcesConfig(workday: workday)).isEmpty else {
                return nil
            }
            return try Self.encodeJSON(incoming)
        default:
            return nil
        }
    }

    public func syncState() throws -> SyncState {
        guard let text = try database.scalarText("SELECT value FROM meta WHERE key = 'sync_state'"),
              let data = text.data(using: .utf8),
              let state = try? JSONDecoder().decode(SyncState.self, from: data) else {
            return SyncState()
        }
        return state
    }

    public func setSyncState(_ state: SyncState) throws {
        let data = try JSONEncoder().encode(state)
        guard let text = String(data: data, encoding: .utf8) else { return }
        try database.execute("INSERT OR REPLACE INTO meta(key, value) VALUES('sync_state', ?)",
                             [.text(text)])
    }

    /// Puts every stored record back in the outbox, for a fresh sync server.
    public func requeueAllForPush() throws {
        let placeholders = Array(repeating: "?", count: SyncRecord.tables.count).joined(separator: ", ")
        try database.execute("UPDATE records SET pending = 1 WHERE tbl IN (\(placeholders))",
                             SyncRecord.tables.sorted().map { .text($0) })
    }

    /// Resets the cursor for a replaced server database and queues everything for push.
    public func resetForNewStore(_ store: String) throws {
        try database.transaction {
            let placeholders = Array(repeating: "?", count: SyncRecord.tables.count).joined(separator: ", ")
            try database.execute("UPDATE records SET pending = 1 WHERE tbl IN (\(placeholders))",
                                 SyncRecord.tables.sorted().map { .text($0) })
            let state = SyncState(cursor: 0, store: store)
            let data = try JSONEncoder().encode(state)
            guard let text = String(data: data, encoding: .utf8) else { return }
            try database.execute("INSERT OR REPLACE INTO meta(key, value) VALUES('sync_state', ?)",
                                 [.text(text)])
        }
    }
}
