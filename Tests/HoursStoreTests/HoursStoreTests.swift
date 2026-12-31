import Foundation
import HoursCore
import SQLite3
import XCTest
@testable import HoursStore

final class HoursStoreTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("HoursStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func fileURL(_ name: String = "hours.db") -> URL {
        root.appendingPathComponent(name)
    }

    private let base = Date(timeIntervalSince1970: 1_766_174_220.123)

    private func evidence(_ id: String, kind: Evidence.Kind = .commit, start: Date, project: String? = "ORCH",
                          machine: String = "Alpha", app: String? = nil, detail: String? = nil) -> Evidence {
        Evidence(id: id, kind: kind, start: start, end: start, project: project, machine: machine,
                 app: app, localDetail: detail)
    }

    private func rawSQLiteText(_ path: String, _ sql: String) -> String? {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle else { return nil }
        defer { sqlite3_close(handle) }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) else { return nil }
        return String(cString: text)
    }

    private func rawSQLiteExecute(_ path: String, _ sql: String) throws {
        var handle: OpaquePointer?
        defer { if let handle { sqlite3_close(handle) } }
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK, let handle else {
            throw StoreError("could not open test database")
        }
        sqlite3_busy_timeout(handle, 2000)
        var message: UnsafeMutablePointer<CChar>?
        let code = sqlite3_exec(handle, sql, nil, nil, &message)
        if message != nil { sqlite3_free(message) }
        if code != SQLITE_OK { throw StoreError("test sql failed") }
    }

    // MARK: - File, schema, defaults

    func testFileModeWALAndSchemaVersion() async throws {
        let url = fileURL()
        let store = try HoursStore(url: url, machine: "Alpha")
        _ = try await store.projects()

        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(rawSQLiteText(url.path, "PRAGMA journal_mode"), "wal")
        XCTAssertEqual(rawSQLiteText(url.path, "PRAGMA user_version"), "1")
    }

    func testMemoryStoreStartsEmpty() async throws {
        let store = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Alpha")
        let codes = try await store.codes()
        let projects = try await store.projects()
        let rules = try await store.rules()
        XCTAssertTrue(codes.isEmpty)
        XCTAssertTrue(projects.isEmpty)
        XCTAssertTrue(rules.isEmpty)
    }

    func testLegacySeededRowsStayUntouchedUntilImportTouchesThem() async throws {
        let url = fileURL()
        let store = try HoursStore(url: url, machine: "Alpha")
        let initialProjects = try await store.projects()
        let initialCodes = try await store.codes()
        let initialRules = try await store.rules()
        let initialPending = try await store.pendingRecords(limit: 100)
        XCTAssertTrue(initialProjects.isEmpty)
        XCTAssertTrue(initialCodes.isEmpty)
        XCTAssertTrue(initialRules.isEmpty)
        XCTAssertTrue(initialPending.isEmpty)

        let body = #"{"order":0,"item":{"name":"LARK","patterns":["lark"]}}"#
        try rawSQLiteExecute(url.path, """
            INSERT INTO records(tbl, id, updated_ms, machine, deleted, pending, body)
            VALUES('projects', 'LARK', 0, 'defaults', 0, 0, '\(body)')
            """)

        let reopened = try HoursStore(url: url, machine: "Alpha")
        let projects = try await reopened.projects()
        XCTAssertEqual(projects, [ProjectDefinition(name: "LARK", patterns: ["lark"])])
        XCTAssertEqual(rawSQLiteText(url.path,
            "SELECT updated_ms FROM records WHERE tbl = 'projects' AND id = 'LARK'"), "0")
        XCTAssertEqual(rawSQLiteText(url.path,
            "SELECT machine FROM records WHERE tbl = 'projects' AND id = 'LARK'"), "defaults")
        let beforeImport = try await reopened.pendingRecords(limit: 100)
        XCTAssertTrue(beforeImport.isEmpty)

        // Importing the same content touches the seeded row and queues a normal pending row.
        let setup = SetupFile(version: 1, projects: [ProjectDefinition(name: "LARK", patterns: ["lark"])])
        try await reopened.importSetup(setup)
        let pending = try await reopened.pendingRecords(limit: 100)
        XCTAssertEqual(pending.map(\.id), ["LARK"])
        XCTAssertNotEqual(rawSQLiteText(url.path,
            "SELECT updated_ms FROM records WHERE tbl = 'projects' AND id = 'LARK'"), "0")
        XCTAssertEqual(rawSQLiteText(url.path,
            "SELECT machine FROM records WHERE tbl = 'projects' AND id = 'LARK'"), "Alpha")

        // Importing the same file again changes nothing.
        try await reopened.markPushed(pending)
        try await reopened.importSetup(setup)
        let afterSecondImport = try await reopened.pendingRecords(limit: 100)
        XCTAssertTrue(afterSecondImport.isEmpty)
        let afterProjects = try await reopened.projects()
        XCTAssertEqual(afterProjects, projects)
    }

    // MARK: - Evidence

    func testReplaceEvidenceAddsUpdatesDeletesAndSecondCallIsQuiet() async throws {
        let store = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Alpha")
        let interval = DateInterval(start: base, end: base.addingTimeInterval(3600))
        let e1 = evidence("e1", start: base.addingTimeInterval(10), detail: "secret subject")
        let e2 = evidence("e2", kind: .prompt, start: base.addingTimeInterval(20), detail: "secret prompt")

        try await store.replaceEvidence([e1, e2], kinds: [.commit, .prompt], in: interval)
        let list = try await store.evidence(in: interval)
        XCTAssertEqual(Set(list.map(\.id)), ["e1", "e2"])
        XCTAssertEqual(list.first { $0.id == "e1" }?.localDetail, "secret subject")
        XCTAssertEqual(list.first { $0.id == "e1" }?.start, base.addingTimeInterval(10).roundedToMilliseconds())

        let pending = try await store.pendingRecords(limit: 100)
        XCTAssertEqual(Set(pending.map(\.id)), ["e1", "e2"])
        for record in pending {
            let raw = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
            XCTAssertFalse(raw.contains("localDetail"))
            XCTAssertFalse(raw.contains("secret"))
            guard let bodyValue = record.body, case .object(let body) = bodyValue else {
                return XCTFail("missing evidence body")
            }
            let expectedStart = base.addingTimeInterval(record.id == "e1" ? 10 : 20)
            XCTAssertEqual(body["start"], .string(SyncTimeString(expectedStart)))
            XCTAssertEqual(body["end"], .string(SyncTimeString(expectedStart)))
            for (key, value) in body {
                switch value {
                case .string(let text):
                    XCTAssertLessThanOrEqual(text.count, 500, key)
                case .null:
                    break
                default:
                    XCTFail("evidence body value for \(key) is not a string or null")
                }
            }
        }

        try await store.markPushed(pending)
        let value8 = try await store.pendingRecords(limit: 100).isEmpty
        XCTAssertTrue(value8)

        // The identical call changes nothing and queues nothing.
        try await store.replaceEvidence([e1, e2], kinds: [.commit, .prompt], in: interval)
        let value9 = try await store.pendingRecords(limit: 100).isEmpty
        XCTAssertTrue(value9)

        // Update e1 and drop e2.
        let changed = evidence("e1", start: base.addingTimeInterval(10), project: "ELM", detail: "new detail")
        try await store.replaceEvidence([changed], kinds: [.commit, .prompt], in: interval)
        let pendingAfter = try await store.pendingRecords(limit: 100)
        XCTAssertEqual(Set(pendingAfter.map(\.id)), ["e1", "e2"])
        XCTAssertEqual(pendingAfter.first { $0.id == "e2" }?.deleted, true)
        XCTAssertNil(pendingAfter.first { $0.id == "e2" }?.body)
        let after = try await store.evidence(in: interval)
        XCTAssertEqual(after.map(\.id), ["e1"])
        XCTAssertEqual(after.first?.project, "ELM")
        XCTAssertEqual(after.first?.localDetail, "new detail")

        try await store.markPushed(pendingAfter)
        try await store.replaceEvidence([changed], kinds: [.commit, .prompt], in: interval)
        let value10 = try await store.pendingRecords(limit: 100).isEmpty
        XCTAssertTrue(value10)
        let value11 = try await store.evidence(in: interval).map(\.id)
        XCTAssertEqual(value11, ["e1"])
    }

    func testSharedEvidenceMergingRules() async throws {
        let interval = DateInterval(start: base, end: base.addingTimeInterval(3600))
        let start = base.addingTimeInterval(5)

        // A row from another Mac differs only in machine and localDetail: keep the live row.
        let storeA = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Alpha")
        try await storeA.replaceEvidence([evidence("shared", start: start, machine: "Alpha", detail: "from A")],
                                         kinds: [.commit], in: interval)
        let fromA = try await storeA.pendingRecords(limit: 100)
        try await storeA.markPushed(fromA)

        let storeB = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Beta")
        try await storeB.apply(fromA)
        try await storeB.replaceEvidence([evidence("shared", start: start, machine: "Beta", detail: "from B")],
                                         kinds: [.commit], in: interval)
        let onB = try await storeB.evidence(in: interval)
        XCTAssertEqual(onB.first?.machine, "Alpha")
        XCTAssertEqual(onB.first?.localDetail, "from B")
        let value12 = try await storeB.pendingRecords(limit: 100).isEmpty
        XCTAssertTrue(value12)

        // A real Mac name beats elsewhere, and once real it stays put.
        let storeC = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Beta")
        try await storeC.replaceEvidence([evidence("commit1", start: start, machine: Evidence.elsewhere)],
                                         kinds: [.commit], in: interval)
        try await storeC.markPushed(try await storeC.pendingRecords(limit: 100))
        try await storeC.replaceEvidence([evidence("commit1", start: start, machine: "Alpha")],
                                         kinds: [.commit], in: interval)
        let promoted = try await storeC.pendingRecords(limit: 100)
        XCTAssertEqual(promoted.count, 1)
        if let promotedBody = promoted.first?.body, case .object(let body) = promotedBody {
            XCTAssertEqual(body["machine"], .string("Alpha"))
        } else {
            XCTFail("missing promoted body")
        }
        try await storeC.markPushed(promoted)
        try await storeC.replaceEvidence([evidence("commit1", start: start, machine: Evidence.elsewhere)],
                                         kinds: [.commit], in: interval)
        let value13 = try await storeC.pendingRecords(limit: 100).isEmpty
        XCTAssertTrue(value13)
        let value14 = try await storeC.evidence(in: interval).first?.machine
        XCTAssertEqual(value14, "Alpha")

        // This Mac may delete a row only when it carries its own name.
        let storeD = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Beta")
        try await storeD.replaceEvidence([evidence("own", start: start, machine: "Beta"),
                                          evidence("theirs", start: start, machine: "Alpha"),
                                          evidence("unknown", start: start, machine: Evidence.elsewhere)],
                                         kinds: [.commit], in: interval)
        try await storeD.markPushed(try await storeD.pendingRecords(limit: 100))
        try await storeD.replaceEvidence([], kinds: [.commit], in: interval)
        let deletes = try await storeD.pendingRecords(limit: 100)
        XCTAssertEqual(deletes.map(\.id), ["own"])
        XCTAssertEqual(deletes.first?.deleted, true)
        let value15 = Set(try await storeD.evidence(in: interval).map(\.id))
        XCTAssertEqual(value15, ["theirs", "unknown"])
    }

    func testReplacingOneDayLeavesItemsAtTheNextMidnightAlone() async throws {
        let store = try HoursStore(url: fileURL(), machine: "A")
        let midnight = Date(timeIntervalSince1970: 1_797_000_000)
        let day = DateInterval(start: midnight.addingTimeInterval(-86_400), end: midnight)
        let next = DateInterval(start: midnight, duration: 86_400)
        try await store.replaceEvidence([evidence("next", start: midnight, machine: "A")], kinds: [.commit], in: next)
        try await store.replaceEvidence([], kinds: [.commit], in: day)
        let kept = try await store.evidence(in: next)
        XCTAssertEqual(kept.map(\.id), ["next"])
    }

    func testKeepingMissingAddsWithoutDeleting() async throws {
        let store = try HoursStore(url: fileURL(), machine: "Alpha")
        let interval = DateInterval(start: base, duration: 600)
        try await store.replaceEvidence([evidence("old", start: base)], kinds: [.commit], in: interval)
        try await store.replaceEvidence([evidence("new", start: base)], kinds: [.commit], in: interval, keepingMissing: true)
        let kept = try await store.evidence(in: interval)
        XCTAssertEqual(kept.map(\.id), ["new", "old"])
    }

    /// Each Mac may see the same commit under another project name. They must settle, not take turns.
    func testTwoMacsWithDifferentFactsSettle() async throws {
        let start = Date(timeIntervalSince1970: 1_797_000_000)
        let interval = DateInterval(start: start, duration: 86_400)
        for (machineA, machineB) in [("A", "B"), ("A", Evidence.elsewhere), (Evidence.elsewhere, Evidence.elsewhere)] {
            let a = try HoursStore(url: fileURL("a-\(machineA)-\(machineB).db"), machine: "A")
            let b = try HoursStore(url: fileURL("b-\(machineA)-\(machineB).db"), machine: "B")
            var writes = 0
            for _ in 0..<4 {
                for (mine, other, seen) in [(a, b, evidence("x", start: start, project: "repo:fork", machine: machineA)),
                                            (b, a, evidence("x", start: start, project: "ORCH", machine: machineB))] {
                    try await mine.replaceEvidence([seen], kinds: [.commit], in: interval)
                    let pending = try await mine.pendingRecords(limit: 100)
                    writes += pending.count
                    try await mine.markPushed(pending)
                    try await other.apply(pending)
                }
            }
            let left = try await a.evidence(in: interval), right = try await b.evidence(in: interval)
            XCTAssertEqual(left.map(\.project), right.map(\.project))
            XCTAssertLessThanOrEqual(writes, 2, "\(machineA) and \(machineB) keep overwriting each other")
        }
    }

    func testEvidenceIntervalEdgesAndKinds() async throws {
        let store = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Alpha")
        let interval = DateInterval(start: base, end: base.addingTimeInterval(600))
        let before = evidence("before", start: base.addingTimeInterval(-1))
        let atStart = evidence("start", start: base)
        let atEnd = evidence("end", start: base.addingTimeInterval(600))
        let after = evidence("after", start: base.addingTimeInterval(601))
        let otherKind = evidence("other", kind: .call, start: base.addingTimeInterval(30))
        try await store.replaceEvidence([before, atStart, atEnd, after, otherKind],
                                        kinds: [.commit], in: interval)
        let kept = try await store.evidence(in: interval)
        XCTAssertEqual(Set(kept.map(\.id)), ["start"])
    }

    // MARK: - Settings

    func testSaveListsOnlyChangedMovedOrRemovedItems() async throws {
        let store = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Alpha")
        try await store.saveProjects([])
        try await store.markPushed(try await store.pendingRecords(limit: 1000))
        let value16 = try await store.projects().isEmpty
        XCTAssertTrue(value16)

        let p1 = ProjectDefinition(name: "P1", patterns: ["one"])
        let p2 = ProjectDefinition(name: "P2", patterns: ["two"])
        let p3 = ProjectDefinition(name: "P3", patterns: ["three"])
        try await store.saveProjects([p1, p2, p3])
        let added = try await store.pendingRecords(limit: 100)
        XCTAssertEqual(Set(added.map(\.id)), ["P1", "P2", "P3"])
        try await store.markPushed(added)

        try await store.saveProjects([p2, p1, p3])
        let moved = try await store.pendingRecords(limit: 100)
        XCTAssertEqual(Set(moved.map(\.id)), ["P1", "P2"])
        let p2Record = moved.first { $0.id == "P2" }
        if let movedBody = p2Record?.body, case .object(let body) = movedBody,
           case .int(let order)? = body["order"] {
            XCTAssertEqual(order, 0)
            if let itemValue = body["item"], case .object(let item) = itemValue {
                XCTAssertEqual(item["name"], .string("P2"))
            } else {
                XCTFail("missing item")
            }
        } else {
            XCTFail("missing order body")
        }
        try await store.markPushed(moved)
        try await store.saveProjects([p2, p1, p3])
        let value17 = try await store.pendingRecords(limit: 100).isEmpty
        XCTAssertTrue(value17)
        let value18 = try await store.projects().map(\.name)
        XCTAssertEqual(value18, ["P2", "P1", "P3"])

        var edited = p2
        edited.patterns.append("extra")
        try await store.saveProjects([edited, p1, p3])
        let updates = try await store.pendingRecords(limit: 100)
        XCTAssertEqual(updates.map(\.id), ["P2"])
        try await store.markPushed(updates)

        try await store.saveProjects([edited, p1])
        let removed = try await store.pendingRecords(limit: 100)
        XCTAssertEqual(removed.map(\.id), ["P3"])
        XCTAssertEqual(removed.first?.deleted, true)
        let value19 = try await store.projects().map(\.name)
        XCTAssertEqual(value19, ["P2", "P1"])
    }

    func testSavingAnEditKeepsWhatArrivedMeanwhile() async throws {
        let store = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Alpha")
        let a = TimeCode(code: "A", name: "A"), b = TimeCode(code: "B", name: "B"), c = TimeCode(code: "C", name: "C")
        try await store.saveCodes([a, b])
        // The other Mac adds C, renames B's label and the form still holds [A, B].
        var changedB = b
        changedB.name = "B2"
        try await store.saveCodes([a, c, changedB])
        var edited = a
        edited.name = "Mine"
        try await store.saveCodes([edited, b], basedOn: [a, b])
        let merged = try await store.codes()
        XCTAssertEqual(merged, [edited, c, changedB])

        // Deleting still deletes, and something deleted elsewhere does not come back.
        try await store.saveCodes([c, changedB], basedOn: merged)
        let afterDelete = try await store.codes()
        XCTAssertEqual(afterDelete, [c, changedB])
        try await store.saveCodes([edited, changedB], basedOn: [edited, c, changedB])
        let final = try await store.codes()
        XCTAssertEqual(final, [changedB])
    }

    func testMergingListsKeepsTheRightOrder() {
        // Items are "id" or "id:content"; same ID, different content is an edit.
        func merge(_ edited: String, base: String, current: String) -> String {
            func list(_ text: String) -> [String] { text.split(separator: " ").map(String.init) }
            return HoursStore.merge(list(edited), base: list(base), current: list(current)) { String($0.prefix(1)) }
                .joined(separator: " ")
        }
        XCTAssertEqual(merge("A B:x", base: "A B", current: "B A"), "B:x A", "an edit keeps the synced order")
        XCTAssertEqual(merge("A", base: "A B", current: "A B C"), "A C", "a new item stays after what is left")
        XCTAssertEqual(merge("B A C", base: "A B C", current: "A B D C"), "B D A C", "the user's order wins")
        XCTAssertEqual(merge("N A B", base: "A B", current: "B A"), "N B A", "a new rule stays on top")
        XCTAssertEqual(merge("A N B", base: "A B", current: "A C B"), "A N C B")
        XCTAssertEqual(merge("A:x B", base: "A B", current: "B"), "A:x B", "an edited item survives a deletion")
        XCTAssertEqual(merge("A B", base: "A B", current: "B"), "B", "a deleted item stays deleted")
        XCTAssertEqual(merge("A D:mine", base: "A", current: "A D:theirs"), "A D:mine")
        XCTAssertEqual(merge("", base: "A", current: "A"), "")
    }

    func testRenamingACodeMovesRulesAndCorrectionsButNotConfirmedDays() async throws {
        let store = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Alpha")
        try await TestSetup.seed(store)
        let start = Date(timeIntervalSince1970: 1_798_000_000)
        let interval = DateInterval(start: start, duration: 7200)
        let mine = Correction(start: start, end: start.addingTimeInterval(3600), code: "ORCH")
        let other = Correction(start: start.addingTimeInterval(3600), end: start.addingTimeInterval(7200), code: "ELM")
        try await store.save(mine)
        try await store.save(other)
        let day = DayKey("2026-12-22")
        let booked = Allocation(start: start, end: start.addingTimeInterval(3600), project: "ORCH", code: "ORCH",
                                status: .assigned, confidence: .high, decidedBy: "You", reason: "Call", evidenceIDs: [])
        try await store.confirm(DayResult(day: day, allocations: [booked]), at: start)

        let before = try await store.codes()
        let renamed = before.map { code -> TimeCode in
            var copy = code
            if copy.code == "ORCH" { copy.code = "EPM-1" }
            return copy
        }
        try await store.saveCodes(renamed, basedOn: before, renaming: "ORCH", to: "EPM-1")
        let codes = try await store.codes()
        XCTAssertEqual(codes, renamed)
        let rules = try await store.rules()
        XCTAssertEqual(rules.first?.assign.map(\.code), ["EPM-1", "PRESALES"])
        XCTAssertEqual(rules.first?.assign.first?.maxHoursPerDay, 2)
        let corrections = try await store.corrections(in: interval)
        XCTAssertEqual(corrections.map(\.code), ["EPM-1", "ELM"])
        XCTAssertEqual(corrections.first?.id, mine.id)
        let confirmed = try await store.confirmed(day)
        XCTAssertEqual(confirmed?.allocations.map(\.code), ["ORCH"])
    }

    func testApplySkipsAListItemStoredUnderAnotherName() async throws {
        let source = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Beta")
        try await source.saveCodes([TimeCode(code: "NEW", name: "New")])
        let sent = try await source.pendingRecords(limit: 100)
        var record = try XCTUnwrap(sent.first { $0.table == "codes" && $0.id == "NEW" })
        record.id = "OTHER"
        let store = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Alpha")
        try await TestSetup.seed(store)
        try await store.apply([record])
        let codes = try await store.codes()
        XCTAssertEqual(codes, TestSetup.codes)
    }

    func testCodesAndRulesOrderAndChanges() async throws {
        let store = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Alpha")
        try await TestSetup.seed(store)
        var codes = try await store.codes()
        codes.reverse()
        try await store.saveCodes(codes)
        let codeRecords = try await store.pendingRecords(limit: 100)
        XCTAssertEqual(Set(codeRecords.map(\.id)), Set(codes.map(\.code)).subtracting(["ELM"]))
        let value20 = try await store.codes().map(\.code)
        XCTAssertEqual(value20, codes.map(\.code))
        try await store.markPushed(codeRecords)

        var rules = try await store.rules()
        let changed = Rule(id: rules[0].id, name: "Renamed", match: rules[0].match)
        rules[0] = changed
        try await store.saveRules(rules)
        let ruleRecords = try await store.pendingRecords(limit: 100)
        XCTAssertEqual(ruleRecords.map(\.id), [changed.id.uuidString])
        let value21 = try await store.rules().first?.name
        XCTAssertEqual(value21, "Renamed")
    }

    // MARK: - Corrections and confirmations

    func testCorrectionsAndConfirmations() async throws {
        let store = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Alpha")
        let interval = DateInterval(start: base, end: base.addingTimeInterval(3600))
        let c1 = Correction(start: base.addingTimeInterval(60), end: base.addingTimeInterval(120), code: "ORCH")
        let c2 = Correction(start: base.addingTimeInterval(10_000), end: base.addingTimeInterval(10_100), code: nil)
        try await store.save(c1)
        try await store.save(c2)
        try await store.save(c1)
        let corrections = try await store.corrections(in: interval)
        XCTAssertEqual(corrections, [c1])
        let pending = try await store.pendingRecords(limit: 100)
        XCTAssertEqual(Set(pending.map(\.id)), [c1.id.uuidString, c2.id.uuidString])
        try await store.markPushed(pending)

        var edited = c1
        edited.code = "ELM"
        try await store.save(edited)
        let value22 = try await store.corrections(in: interval)
        XCTAssertEqual(value22, [edited])
        let editRecords = try await store.pendingRecords(limit: 100)
        XCTAssertEqual(editRecords.map(\.id), [c1.id.uuidString])
        try await store.markPushed(editRecords)

        try await store.deleteCorrection(c1.id)
        let deleteRecords = try await store.pendingRecords(limit: 100)
        XCTAssertEqual(deleteRecords.map(\.id), [c1.id.uuidString])
        XCTAssertEqual(deleteRecords.first?.deleted, true)
        let value23 = try await store.corrections(in: interval).isEmpty
        XCTAssertTrue(value23)
        try await store.markPushed(deleteRecords)
        try await store.deleteCorrection(c1.id)
        let value24 = try await store.pendingRecords(limit: 100).isEmpty
        XCTAssertTrue(value24)

        let day = DayKey("2026-12-22")
        let allocation = Allocation(start: base, end: base.addingTimeInterval(600), project: "ORCH", code: "ORCH",
                                    status: .assigned, confidence: .high, decidedBy: "Rule", reason: "Rule",
                                    evidenceIDs: ["e1"])
        let result = DayResult(day: day, allocations: [allocation])
        let confirmedAt = base.addingTimeInterval(3600)
        try await store.confirm(result, at: confirmedAt)
        let confirmed = try await store.confirmed(day)
        XCTAssertEqual(confirmed?.allocations, [allocation])
        XCTAssertEqual(confirmed?.confirmedAt, confirmedAt.roundedToMilliseconds())
        let confirmRecords = try await store.pendingRecords(limit: 100)
        XCTAssertEqual(confirmRecords.map(\.id), [day.description])
        try await store.markPushed(confirmRecords)

        try await store.confirm(result, at: confirmedAt)
        let value25 = try await store.pendingRecords(limit: 100).isEmpty
        XCTAssertTrue(value25)

        let laterResult = DayResult(day: day, allocations: [allocation], confirmedAt: nil)
        try await store.confirm(laterResult, at: confirmedAt.addingTimeInterval(60))
        let laterRecords = try await store.pendingRecords(limit: 100)
        XCTAssertEqual(laterRecords.count, 1)
        try await store.markPushed(laterRecords)
        // Even when the supplied date is earlier than the row it replaces, the edit is newer.
        try await store.confirm(DayResult(day: day, allocations: [], confirmedAt: nil), at: base)
        let skewed = try await store.pendingRecords(limit: 100)
        XCTAssertEqual(skewed.count, 1)
        XCTAssertGreaterThan(skewed[0].updatedAt, laterRecords[0].updatedAt)
        let value26 = try await store.confirmed(day)?.confirmedAt
        XCTAssertEqual(value26, base.roundedToMilliseconds())

        try await store.unconfirm(day)
        let unconfirmed = try await store.pendingRecords(limit: 100)
        XCTAssertEqual(unconfirmed.first?.deleted, true)
        let value27 = try await store.confirmed(day)
        XCTAssertNil(value27)
    }

    // MARK: - Sync queue, apply, changes, future data

    private func projectBody(_ name: String, pattern: String? = nil, order: Int = 0,
                             extra: [String: JSONValue] = [:]) -> JSONValue {
        var item: [String: JSONValue] = [
            "name": .string(name),
            "patterns": .array([.string(pattern ?? name.lowercased())]),
        ]
        for (key, value) in extra { item[key] = value }
        return .object(["order": .int(Int64(order)), "item": .object(item)])
    }

    func testPendingPagingMarkPushedAndStaleMark() async throws {
        let store = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Alpha")
        let interval = DateInterval(start: base, end: base.addingTimeInterval(3600))
        try await store.replaceEvidence([
            evidence("a", start: base.addingTimeInterval(1)),
            evidence("b", start: base.addingTimeInterval(2)),
            evidence("c", start: base.addingTimeInterval(3)),
        ], kinds: [.commit], in: interval)
        let first = try await store.pendingRecords(limit: 2)
        XCTAssertEqual(first.count, 2)
        try await store.markPushed(first)
        let rest = try await store.pendingRecords(limit: 2)
        XCTAssertEqual(rest.count, 1)
        try await store.markPushed(rest)
        let value28 = try await store.pendingRecords(limit: 2).isEmpty
        XCTAssertTrue(value28)

        // A local edit after a record was fetched must not be marked pushed by the old copy.
        let e = evidence("stale", start: base.addingTimeInterval(4))
        try await store.replaceEvidence([e], kinds: [.commit], in: interval)
        let old = try await store.pendingRecords(limit: 100)
        let updated = evidence("stale", start: base.addingTimeInterval(4), project: "ELM")
        try await store.replaceEvidence([updated], kinds: [.commit], in: interval)
        try await store.markPushed(old)
        let now = try await store.pendingRecords(limit: 100)
        XCTAssertEqual(now.count, 1)
        XCTAssertNotEqual(now[0].updatedAt, old[0].updatedAt)
        if let bodyValue = now[0].body, case .object(let body) = bodyValue {
            XCTAssertEqual(body["project"], .string("ELM"))
        } else {
            XCTFail("missing body")
        }
        try await store.markPushed(now)
        let value29 = try await store.pendingRecords(limit: 100).isEmpty
        XCTAssertTrue(value29)
    }

    func testApplyConflictsTiesAndDeletes() async throws {
        let store = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Alpha")
        let interval = DateInterval(start: base, end: base.addingTimeInterval(3600))
        let local = evidence("x", start: base.addingTimeInterval(10), project: "Local")
        try await store.replaceEvidence([local], kinds: [.commit], in: interval)
        let pendingLocal = try await store.pendingRecords(limit: 1)
        let localRecord = try XCTUnwrap(pendingLocal.first)

        let old = SyncRecord(table: "evidence", id: "x", updatedAt: Date(timeIntervalSince1970: 1_000),
                             machine: "Zeta", body: localRecord.body)
        try await store.apply([old])
        let value30 = try await store.evidence(in: interval).first?.project
        XCTAssertEqual(value30, "Local")
        let value31 = try await store.pendingRecords(limit: 10).count
        XCTAssertEqual(value31, 1)

        var newerBody = localRecord.body
        if let bodyValue = newerBody, case .object(var object) = bodyValue {
            object["project"] = .string("Remote")
            newerBody = .object(object)
        }
        let newer = SyncRecord(table: "evidence", id: "x", updatedAt: Date(timeIntervalSince1970: 4_000_000_000),
                               machine: "Zeta", body: newerBody)
        try await store.apply([newer])
        let value32 = try await store.evidence(in: interval).first?.project
        XCTAssertEqual(value32, "Remote")
        let value33 = try await store.pendingRecords(limit: 10).isEmpty
        XCTAssertTrue(value33)
        try await store.apply([newer])
        let value34 = try await store.evidence(in: interval).first?.project
        XCTAssertEqual(value34, "Remote")

        // Tie: the larger machine name wins, regardless of arrival order.
        let time = Date(timeIntervalSince1970: 1_800_000_000)
        let alpha = SyncRecord(table: "projects", id: "Tie", updatedAt: time, machine: "Alpha",
                               body: projectBody("Tie", pattern: "Alpha"))
        let zeta = SyncRecord(table: "projects", id: "Tie", updatedAt: time, machine: "Zeta",
                              body: projectBody("Tie", pattern: "Zeta"))
        let s1 = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "One")
        let s2 = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Two")
        try await s1.apply([alpha, zeta])
        try await s2.apply([zeta, alpha])
        let value35 = try await s1.projects().first { $0.name == "Tie" }?.patterns.first
        XCTAssertEqual(value35, "Zeta")
        let value36 = try await s2.projects().first { $0.name == "Tie" }?.patterns.first
        XCTAssertEqual(value36, "Zeta")

        // A winning delete removes the row, and an older live record cannot bring it back.
        let delete = SyncRecord(table: "evidence", id: "x", updatedAt: Date(timeIntervalSince1970: 5_000_000_000),
                                machine: "Zeta", deleted: true, body: nil)
        try await store.apply([delete])
        let value37 = try await store.evidence(in: interval).isEmpty
        XCTAssertTrue(value37)
        try await store.apply([newer])
        let value38 = try await store.evidence(in: interval).isEmpty
        XCTAssertTrue(value38)
    }

    func testApplySkipsUnknownAndBadRecordsButKeepsGoodOnes() async throws {
        let store = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Alpha")
        let unknown = SyncRecord(table: "future_table", id: "1", updatedAt: Date(timeIntervalSince1970: 2_000),
                                 machine: "Other", body: .object(["x": .int(1)]))
        let badEvidence = SyncRecord(table: "evidence", id: "bad", updatedAt: Date(timeIntervalSince1970: 2_000),
                                     machine: "Other",
                                     body: .object(["id": .string("bad"), "kind": .string("commit"),
                                                    "start": .int(123), "end": .int(123),
                                                    "machine": .string("Other")]))
        let good = SyncRecord(table: "projects", id: "Future", updatedAt: Date(timeIntervalSince1970: 2_000),
                              machine: "Other", body: projectBody("Future", extra: ["laterField": .bool(true)]))
        let correction = Correction(start: base, end: base.addingTimeInterval(30), code: nil)
        let cJSON: JSONValue = .object([
            "item": .object([
                "id": .string(correction.id.uuidString),
                "start": .string(SyncTimeString(correction.start)),
                "end": .string(SyncTimeString(correction.end)),
                "code": .null,
            ]),
        ])
        let badCorrection = SyncRecord(table: "corrections", id: "not-a-uuid",
                                       updatedAt: Date(timeIntervalSince1970: 2_000),
                                       machine: "Other", body: cJSON)
        try await store.apply([unknown, badEvidence, good, badCorrection])

        let value39 = try await store.projects().contains { $0.name == "Future" && $0.patterns == ["future"] }
        XCTAssertTrue(value39)
        let value40 = try await store.corrections(in: DateInterval(start: base, duration: 100)).isEmpty
        XCTAssertTrue(value40)
        let value41 = try await store.evidence(in: DateInterval(start: base, duration: 100)).isEmpty
        XCTAssertTrue(value41)
    }

    func testChangesStreamsPerObserverAndAfterSync() async throws {
        let store = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Alpha")
        let one = store.changes
        let two = store.changes
        var first = one.makeAsyncIterator()
        var second = two.makeAsyncIterator()

        try await store.saveProjects([ProjectDefinition(name: "One", patterns: ["one"])])
        let event1: Void? = await first.next()
        let event2: Void? = await second.next()
        XCTAssertNotNil(event1)
        XCTAssertNotNil(event2)

        let remote = SyncRecord(table: "projects", id: "Two", updatedAt: Date(timeIntervalSince1970: 3_000),
                                machine: "Other", body: projectBody("Two", order: 1))
        try await store.apply([remote])
        let event3: Void? = await first.next()
        let event4: Void? = await second.next()
        XCTAssertNotNil(event3)
        XCTAssertNotNil(event4)
        let value42 = try await store.projects().map(\.name)
        XCTAssertEqual(value42, ["One", "Two"])
    }

    func testSyncStateAndRequeuePersistence() async throws {
        let url = fileURL()
        let store = try HoursStore(url: url, machine: "Alpha")
        try await TestSetup.seed(store)
        let value43 = try await store.syncState()
        XCTAssertEqual(value43, SyncState())
        try await store.setSyncState(SyncState(cursor: 7, store: "store-a"))
        let value44 = try await store.syncState()
        XCTAssertEqual(value44, SyncState(cursor: 7, store: "store-a"))

        try await store.replaceEvidence([evidence("e", start: base)], kinds: [.commit],
                                        in: DateInterval(start: base, duration: 10))
        try await store.markPushed(try await store.pendingRecords(limit: 100))
        let value45 = try await store.pendingRecords(limit: 100).isEmpty
        XCTAssertTrue(value45)

        try await store.resetForNewStore("store-b")
        let value46 = try await store.syncState()
        XCTAssertEqual(value46, SyncState(cursor: 0, store: "store-b"))
        let requeued = try await store.pendingRecords(limit: 1000)
        XCTAssertTrue(requeued.contains { $0.table == "evidence" && $0.id == "e" })
        XCTAssertEqual(requeued.filter { $0.table == "evidence" }.map(\.id), ["e"])
        XCTAssertTrue(requeued.contains { $0.table == "projects" })

        let reopened = try HoursStore(url: url, machine: "Alpha")
        let value48 = try await reopened.syncState()
        XCTAssertEqual(value48, SyncState(cursor: 0, store: "store-b"))
    }

    func testUnknownTablesAndColumnsAreNotFatal() async throws {
        let url = fileURL()
        let store = try HoursStore(url: url, machine: "Alpha")
        try await TestSetup.seed(store)
        try await store.replaceEvidence([evidence("e", start: base)], kinds: [.commit],
                                        in: DateInterval(start: base, duration: 10))
        _ = try await store.projects()

        try rawSQLiteExecute(url.path, """
            CREATE TABLE future_table (x TEXT);
            INSERT INTO future_table(x) VALUES('keep');
            ALTER TABLE records ADD COLUMN future_column TEXT;
            UPDATE records SET future_column = 'kept';
            PRAGMA user_version = 99;
            """)

        let reopened = try HoursStore(url: url, machine: "Alpha")
        let value49 = try await reopened.evidence(in: DateInterval(start: base, duration: 10)).map(\.id)
        XCTAssertEqual(value49, ["e"])
        let value50 = try await reopened.projects()
        XCTAssertEqual(value50, TestSetup.projects)
        try await reopened.saveProjects([ProjectDefinition(name: "New", patterns: ["new"])])
        let value51 = try await reopened.projects().map(\.name)
        XCTAssertEqual(value51, ["New"])
        XCTAssertEqual(rawSQLiteText(url.path, "SELECT x FROM future_table"), "keep")
        XCTAssertEqual(rawSQLiteText(url.path, "PRAGMA user_version"), "99")
    }
}

private extension Date {
    func roundedToMilliseconds() -> Date {
        Date(timeIntervalSince1970: (timeIntervalSince1970 * 1000).rounded() / 1000)
    }
}

private func SyncTimeString(_ date: Date) -> String {
    let ms = Int64((date.timeIntervalSince1970 * 1000).rounded())
    let normalized = Date(timeIntervalSince1970: Double(ms) / 1000)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
    let p = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: normalized)
    let fraction = ((ms % 1000) + 1000) % 1000
    return String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ",
                  p.year ?? 0, p.month ?? 0, p.day ?? 0, p.hour ?? 0, p.minute ?? 0, p.second ?? 0, fraction)
}
