import Foundation
import HoursCore
import Testing
@testable import HoursStore

final class WorkdayStoreTests {
    private var root: URL!

    init() throws {

        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkdayStoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {

        if let root { try? FileManager.default.removeItem(at: root) }
    }

    @Test func testOlderStoreWithoutWorkdayUsesDefault() async throws {
        let store = try HoursStore(url: root.appendingPathComponent("old.db"), machine: "Alpha")
        let workday = try await store.workday()
        #expect(workday == .default)
        let pending = try await store.pendingRecords(limit: 100)
        #expect(pending.isEmpty)
    }

    @Test func testSaveWorkdayQueuesOneSettingsRecordAndDeduplicates() async throws {
        let store = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Alpha")
        let custom = Workday(days: [.mon, .tue, .wed], from: "09:00", to: "17:00")
        try await store.saveWorkday(custom)
        let first = try await store.pendingRecords(limit: 100)
        #expect(first.map(\.table) == ["settings"])
        #expect(first.first?.id == "workday")
        let saved = try await store.workday()
        #expect(saved == custom)
        try await store.saveWorkday(custom)
        let second = try await store.pendingRecords(limit: 100)
        #expect(second == first)
        try await store.markPushed(first)
        try await store.saveWorkday(custom)
        let after = try await store.pendingRecords(limit: 100)
        #expect(after.isEmpty)
    }

    @Test func testApplySyncedWorkdayAndRejectBadSettingsRecord() async throws {
        let store = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Alpha")
        let body: JSONValue = .object(["item": .object([
            "days": .array([.string("sat"), .string("sun")]),
            "from": .string("10:00"),
            "to": .string("14:00"),
        ])])
        let good = SyncRecord(table: "settings", id: "workday",
                              updatedAt: Date(timeIntervalSince1970: 2_000), machine: "Beta", body: body)
        let badID = SyncRecord(table: "settings", id: "other",
                               updatedAt: Date(timeIntervalSince1970: 3_000), machine: "Beta", body: body)
        let badBody = SyncRecord(table: "settings", id: "workday",
                                 updatedAt: Date(timeIntervalSince1970: 1_500), machine: "Beta",
                                 body: .object(["nope": .bool(true)]))
        try await store.apply([good, badID, badBody])
        let applied = try await store.workday()
        #expect(applied == Workday(days: [.sat, .sun], from: "10:00", to: "14:00"))
    }

    @Test func testImportSetupSavesWorkdayInOneTransaction() async throws {
        let store = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Alpha")
        let custom = Workday(days: [.mon], from: "07:00", to: "15:00")
        try await store.importSetup(SetupFile(
            version: 1,
            projects: [ProjectDefinition(name: "LARK", patterns: ["lark"])],
            sources: SourcesConfig(workday: custom)
        ))
        let imported = try await store.workday()
        #expect(imported == custom)
        let pending = try await store.pendingRecords(limit: 100)
        #expect(pending.contains { $0.table == "projects" && $0.id == "LARK" })
        #expect(pending.contains { $0.table == "settings" && $0.id == "workday" })
    }

    @Test func testSourcesConfigIsPerMacAndNotSynced() async throws {
        let store = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Alpha")
        let config = SourcesConfig(
            off: ["Copilot"], codeFolders: ["~/code"],
            transcripts: [TranscriptSource(name: "Calls", path: "~/Notes/{project}/*.md")],
            timelines: [TimelineSource(name: "Journal", path: "~/Notes/{date}.md", heading: "Timeline")],
            documents: [DocumentSource(name: "Docs", path: "~/Documents")]
        )
        try await store.saveSourcesConfig(config)
        let loaded = try await store.sourcesConfig()
        #expect(loaded.off == ["Copilot"])
        #expect(loaded.codeFolders == ["~/code"])
        #expect(loaded.transcriptList.map(\.name) == ["Calls"])
        #expect(loaded.workday == nil)
        let pending = try await store.pendingRecords(limit: 100)
        #expect(pending.isEmpty)
    }

    @Test func testReadOnlyStoreReadsWhileAnotherStoreIsOpenAndChangesNothing() async throws {
        let url = root.appendingPathComponent("hours.db")
        let store = try HoursStore(url: url, machine: "Alpha")
        try await store.importSetup(SetupFile(
            version: 1, me: ["rivera"],
            projects: [ProjectDefinition(name: "LARK", patterns: ["lark"])],
            codes: [TimeCode(code: "LARK", name: "Lark")],
            sources: SourcesConfig(workday: Workday(days: [.mon], from: "09:00", to: "17:00"),
                                   documents: [DocumentSource(name: "Docs", path: "~/Documents")])
        ))
        try await store.saveSourcesConfig(SourcesConfig(
            off: ["Copilot"], documents: [DocumentSource(name: "Docs", path: "~/Documents")]
        ))
        let before = try Data(contentsOf: url)
        let readOnly = try HoursStore(readOnlyURL: url)
        let projects = try await readOnly.projects()
        #expect(projects.map(\.name) == ["LARK"])
        let codes = try await readOnly.codes()
        #expect(codes.map(\.code) == ["LARK"])
        let workday = try await readOnly.workday()
        #expect(workday.from == "09:00")
        let sources = try await readOnly.sourcesConfig()
        #expect(sources.offList == ["Copilot"])
        #expect(try Data(contentsOf: url) == before)
        let pending = try await readOnly.pendingRecords(limit: 10)
        #expect(!(pending.contains { $0.table == "settings" && $0.deleted }))
    }

    @Test func testReadOnlyStoreRefusesMissingFile() {
        #expect(throws: (any Error).self) { try HoursStore(readOnlyURL: root.appendingPathComponent("missing.db")) }
    }
}
