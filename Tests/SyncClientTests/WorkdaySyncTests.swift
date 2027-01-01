import Foundation
import HoursCore
import HoursStore
import SyncClient
import Testing

final class WorkdaySyncTests {
    private var root: URL!
    private let base = Date(timeIntervalSince1970: 1_766_174_220.123)

    init() throws {

        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkdaySyncTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit {

        if let root { try? FileManager.default.removeItem(at: root) }
    }

    @Test func testWorkdaySyncsBetweenStores() async throws {
        let server = FakeRegistry.shared.makeServer(token: "secret")
        defer { FakeRegistry.shared.remove(port: server.port) }
        let storeA = try HoursStore(url: root.appendingPathComponent("a.db"), machine: "Alpha")
        let storeB = try HoursStore(url: root.appendingPathComponent("b.db"), machine: "Beta")
        let custom = Workday(days: [.mon, .tue, .thu], from: "08:30", to: "16:30")
        try await storeA.saveWorkday(custom)

        let clientA = SyncClient(store: storeA, server: server.baseURL, token: "secret", session: fakeSession())
        let clientB = SyncClient(store: storeB, server: server.baseURL, token: "secret", session: fakeSession())
        let reportA = try await clientA.sync()
        #expect(reportA.pushed == 1)
        let reportB = try await clientB.sync()
        #expect(reportB.pulled == 1)
        let synced = try await storeB.workday()
        #expect(synced == custom)

        let changed = Workday(days: [.fri], from: "10:00", to: "12:00")
        try await storeB.saveWorkday(changed)
        _ = try await clientB.sync()
        _ = try await clientA.sync()
        let syncedBack = try await storeA.workday()
        #expect(syncedBack == changed)
    }

    @Test func testOlderServiceWithoutSettingsStillSyncsOtherRecords() async throws {
        let server = FakeRegistry.shared.makeServer(token: "secret")
        defer { FakeRegistry.shared.remove(port: server.port) }
        server.rejectTables(["settings"])
        let store = try HoursStore(url: root.appendingPathComponent("old-service.db"), machine: "Alpha")
        let interval = DateInterval(start: base, end: base.addingTimeInterval(3600))
        try await store.replaceEvidence([
            Evidence(id: "e1", kind: .commit, start: base.addingTimeInterval(10), end: base.addingTimeInterval(10),
                     project: "ORCH", machine: "Alpha"),
        ], kinds: [.commit], in: interval)
        try await store.saveWorkday(Workday(days: [.mon], from: "09:00", to: "17:00"))

        let client = SyncClient(store: store, server: server.baseURL, token: "secret", session: fakeSession())
        let report = try await client.sync()
        #expect(report.pushed == 1)
        #expect(server.stored("evidence", "e1") != nil)
        #expect(server.stored("settings", "workday") == nil)
        let pending = try await store.pendingRecords(limit: 100)
        #expect(pending.map(\.table) == ["settings"])
        _ = try await client.sync()
        #expect(server.stored("evidence", "e1") != nil)
    }
}
