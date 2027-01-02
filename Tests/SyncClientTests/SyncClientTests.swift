import Foundation
import HoursCore
import HoursStore
import SyncClient
import Testing

private final class MemoryTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?

    func save(_ token: String) throws {
        lock.lock(); self.token = token; lock.unlock()
    }

    func read() throws -> String? {
        lock.lock(); defer { lock.unlock() }; return token
    }

    func delete() throws {
        lock.lock(); self.token = nil; lock.unlock()
    }
}

private final class RecordingProtocolClient: NSObject, URLProtocolClient, @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var callbackCount: Int {
        lock.lock(); defer { lock.unlock() }; return count
    }

    private func record() {
        lock.lock(); count += 1; lock.unlock()
    }

    func urlProtocol(_ protocol: URLProtocol, wasRedirectedTo request: URLRequest,
                     redirectResponse: URLResponse) { record() }
    func urlProtocol(_ protocol: URLProtocol, cachedResponseIsValid cachedResponse: CachedURLResponse) { record() }
    func urlProtocol(_ protocol: URLProtocol, didReceive response: URLResponse,
                     cacheStoragePolicy policy: URLCache.StoragePolicy) { record() }
    func urlProtocol(_ protocol: URLProtocol, didLoad data: Data) { record() }
    func urlProtocolDidFinishLoading(_ protocol: URLProtocol) { record() }
    func urlProtocol(_ protocol: URLProtocol, didFailWithError error: Error) { record() }
    func urlProtocol(_ protocol: URLProtocol, didReceive challenge: URLAuthenticationChallenge) { record() }
    func urlProtocol(_ protocol: URLProtocol, didCancel challenge: URLAuthenticationChallenge) { record() }
}

@Suite(.serialized)
final class SyncClientTests {
    private var root: URL!
    private let base = Date(timeIntervalSince1970: 1_766_174_220.123)

    init() throws {

        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("SyncClientTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        RecordingState.shared.clear()
    }

    deinit {

        if let root { try? FileManager.default.removeItem(at: root) }
    }

    private func memoryStore(_ machine: String) async throws -> HoursStore {
        let store = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: machine)
        try await TestSetup.seed(store)
        return store
    }

    private func fileStore(_ name: String, machine: String) async throws -> HoursStore {
        let store = try HoursStore(url: root.appendingPathComponent("\(name).db"), machine: machine)
        try await TestSetup.seed(store)
        return store
    }

    private func evidence(_ id: String, kind: Evidence.Kind = .commit, start: Date,
                          project: String? = "ORCH", machine: String, detail: String? = nil) -> Evidence {
        Evidence(id: id, kind: kind, start: start, end: start, project: project, machine: machine,
                 app: nil, localDetail: detail)
    }

    private func codeBody(order: Int, code: String, name: String) -> JSONValue {
        .object([
            "order": .int(Int64(order)),
            "item": .object([
                "code": .string(code),
                "name": .string(name),
                "details": .string(""),
                "projects": .array([]),
                "active": .bool(true),
            ]),
        ])
    }

    private func expectError(_ client: SyncClient, _ expected: SyncError,
                             file: StaticString = #filePath, line: UInt = #line) async {
        do {
            _ = try await client.sync()
            Issue.record("expected \(expected)")
        } catch let error as SyncError {
            #expect(error == expected)
        } catch {
            Issue.record("unexpected error \(error)")
        }
    }

    // MARK: - TokenStore and address checks

    @Test func testTokenStoreProtocolAndKeychainDefaults() throws {
        let store = MemoryTokenStore()
        #expect(try store.read() == nil)
        try store.save("first")
        #expect(try store.read() == "first")
        try store.save("second")
        #expect(try store.read() == "second")
        try store.delete()
        #expect(try store.read() == nil)
        try store.delete()

        #expect(KeychainTokenStore.defaultService == "com.dpalfery.workhours.sync")
        let keychain = KeychainTokenStore()
        #expect(keychain.service == "com.dpalfery.workhours.sync")
        #expect(KeychainTokenStore(service: "other", account: "acct").service == "other")
    }

    @Test func testBadAddressesAndLoopbackAcceptance() async throws {
        let store = try await memoryStore("Alpha")
        let remoteHTTP = SyncClient(store: store, server: URL(string: "http://example.com")!,
                                    token: "t", session: fakeSession())
        await expectError(remoteHTTP, .badAddress)
        let ftp = SyncClient(store: store, server: URL(string: "ftp://127.0.0.1")!,
                             token: "t", session: fakeSession())
        await expectError(ftp, .badAddress)
        let missing = SyncClient(store: store, server: URL(string: "http:///path")!,
                                 token: "t", session: fakeSession())
        await expectError(missing, .badAddress)

        let server = FakeRegistry.shared.makeServer(token: "t")
        defer { FakeRegistry.shared.remove(port: server.port) }
        let localhost = URL(string: "http://localhost:\(server.port)")!
        let client = SyncClient(store: store, server: localhost, token: "t", session: fakeSession())
        let report = try await client.sync()
        #expect(report == SyncReport())
    }

    // MARK: - Errors and redirects

    @Test func testErrorsAndRedirectIsNotFollowed() async throws {
        let store = try await memoryStore("Alpha")

        let unauthorizedServer = FakeRegistry.shared.makeServer(token: "secret")
        defer { FakeRegistry.shared.remove(port: unauthorizedServer.port) }
        let wrongToken = SyncClient(store: store, server: unauthorizedServer.baseURL,
                                    token: "wrong", session: fakeSession())
        await expectError(wrongToken, .unauthorized)
        #expect(unauthorizedServer.requests.count == 1)

        let unreachableServer = FakeRegistry.shared.makeServer(token: "secret")
        defer { FakeRegistry.shared.remove(port: unreachableServer.port) }
        unreachableServer.failNetwork(onRequests: [1])
        let unreachable = SyncClient(store: store, server: unreachableServer.baseURL,
                                     token: "secret", session: fakeSession())
        await expectError(unreachable, .unreachable)
        #expect(unreachableServer.requests.count == 1)

        let rejectedServer = FakeRegistry.shared.makeServer(token: "secret")
        defer { FakeRegistry.shared.remove(port: rejectedServer.port) }
        rejectedServer.enqueueForced(FakeHTTPResponse(status: 422,
            headers: ["Content-Type": "application/json"],
            body: Data("{\"error\":\"record 0: bad\"}".utf8)))
        let rejected = SyncClient(store: store, server: rejectedServer.baseURL,
                                  token: "secret", session: fakeSession())
        await expectError(rejected, .rejected("record 0: bad"))

        let redirectServer = FakeRegistry.shared.makeServer(token: "secret")
        let otherServer = FakeRegistry.shared.makeServer(token: "secret")
        defer {
            FakeRegistry.shared.remove(port: redirectServer.port)
            FakeRegistry.shared.remove(port: otherServer.port)
        }
        redirectServer.redirectOnce(to: otherServer.baseURL.appendingPathComponent("steal").absoluteString)
        let redirect = SyncClient(store: store, server: redirectServer.baseURL,
                                  token: "secret", session: fakeSession())
        do {
            _ = try await redirect.sync()
            Issue.record("expected redirect to be refused")
        } catch let error as SyncError {
            #expect(error == .rejected("HTTP 302"))
        } catch {
            Issue.record("unexpected error \(error)")
        }
        #expect(redirectServer.requests.count == 1)
        #expect(otherServer.requests.isEmpty)
    }

    // MARK: - Paging and bytes

    @Test func testPullThenPushPagingAndNoLocalDetailInBytes() async throws {
        let server = FakeRegistry.shared.makeServer(token: "secret")
        defer { FakeRegistry.shared.remove(port: server.port) }
        let interval = DateInterval(start: base, end: base.addingTimeInterval(3600))

        let storeA = try await memoryStore("Alpha")
        try await storeA.replaceEvidence([
            evidence("e1", kind: .commit, start: base, machine: "Alpha", detail: "secret subject alpha"),
            evidence("e2", kind: .prompt, start: base.addingTimeInterval(30), machine: "Alpha",
                     detail: "secret prompt beta"),
            evidence("e3", kind: .webVisit, start: base.addingTimeInterval(60), machine: "Alpha",
                     detail: "private page title"),
        ], kinds: [.commit, .prompt, .webVisit], in: interval)
        var projects = try await storeA.projects()
        projects[0].patterns.append("extra-edit")
        try await storeA.saveProjects(projects)

        let clientA = SyncClient(store: storeA, server: server.baseURL, token: "secret", session: fakeSession())
        let reportA = try await clientA.sync()
        #expect(reportA.pushed == 4)
        #expect(reportA.pulled == 0)
        #expect(server.recordCount == 4)
        let pendingA = try await storeA.pendingRecords(limit: 100)
        #expect(pendingA.isEmpty)

        let requestsA = server.requests
        #expect(requestsA.count >= 2)
        #expect(requestsA.first?.path.hasSuffix("/v1/pull") ?? false)
        #expect(requestsA.dropFirst().allSatisfy { $0.path.hasSuffix("/v1/push") })
        for request in requestsA where request.path.hasSuffix("/v1/push") {
            let text = String(decoding: request.body, as: UTF8.self)
            #expect(!(text.contains("localDetail")))
            #expect(!(text.contains("secret subject alpha")))
            #expect(!(text.contains("secret prompt beta")))
            #expect(!(text.contains("private page title")))
            let json = try #require(try JSONSerialization.jsonObject(with: request.body) as? [String: Any])
            let records = try #require(json["records"] as? [[String: Any]])
            #expect(!(records.isEmpty))
            for record in records where (record["table"] as? String) == "evidence" {
                let body = try #require(record["body"] as? [String: Any])
                for (key, value) in body {
                    #expect(value is String || value is NSNull, "\(key) has wrong type")
                }
                let id = try #require(body["id"] as? String)
                let start = try #require(body["start"] as? String)
                #expect(start.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z$"#,
                                            options: .regularExpression) != nil)
                let expected = id == "e1" ? base : id == "e2"
                    ? base.addingTimeInterval(30) : base.addingTimeInterval(60)
                #expect(start == isoString(expected))
                #expect(body["end"] as? String == isoString(expected))
            }
        }

        let localOnA = try await storeA.evidence(in: interval)
        #expect(localOnA.first { $0.id == "e1" }?.localDetail == "secret subject alpha")

        let storeB = try await memoryStore("Beta")
        server.setPullLimitOverride(2)
        server.clearRequests()
        let clientB = SyncClient(store: storeB, server: server.baseURL, token: "secret", session: fakeSession())
        let reportB = try await clientB.sync()
        #expect(reportB.pulled == 4)
        #expect(reportB.pushed == 0)
        let pullRequests = server.requests.filter { $0.path.hasSuffix("/v1/pull") }
        #expect(pullRequests.count == 2)
        #expect(pullRequests[0].query["since"] == "0")
        #expect(pullRequests[1].query["since"] != "0")

        let evidenceB = try await storeB.evidence(in: interval)
        #expect(Set(evidenceB.map(\.id)) == ["e1", "e2", "e3"])
        #expect(evidenceB.allSatisfy { $0.localDetail == nil })
        let projectsB = try await storeB.projects()
        #expect(projectsB[0].patterns == projects[0].patterns)
        let check39 = try await storeB.pendingRecords(limit: 100).isEmpty
        #expect(check39)
    }

    @Test func testPushPagesOverTwoThousandRecords() async throws {
        let server = FakeRegistry.shared.makeServer(token: "secret")
        defer { FakeRegistry.shared.remove(port: server.port) }
        let store = try await memoryStore("Alpha")
        let interval = DateInterval(start: base, end: base.addingTimeInterval(100_000))
        var items: [Evidence] = []
        for index in 0..<2001 {
            items.append(evidence("item-\(index)", start: base.addingTimeInterval(Double(index)),
                                  machine: "Alpha"))
        }
        try await store.replaceEvidence(items, kinds: [.commit], in: interval)

        let client = SyncClient(store: store, server: server.baseURL, token: "secret", session: fakeSession())
        let report = try await client.sync()
        #expect(report.pushed == 2001)
        #expect(server.recordCount == 2001)
        let pushes = server.requests.filter { $0.path.hasSuffix("/v1/push") }
        #expect(pushes.count == 2)
        let first = try #require(try JSONSerialization.jsonObject(with: pushes[0].body) as? [String: Any])
        let firstRecords = try #require(first["records"] as? [Any])
        #expect(firstRecords.count == 2000)
        let second = try #require(try JSONSerialization.jsonObject(with: pushes[1].body) as? [String: Any])
        let secondRecords = try #require(second["records"] as? [Any])
        #expect(secondRecords.count == 1)
        let check38 = try await store.pendingRecords(limit: 10).isEmpty
        #expect(check38)
    }

    // MARK: - Offline edits, conflicts, deletes

    @Test func testOfflineEditsBothWaysConvergeAndDeletesPropagate() async throws {
        let server = FakeRegistry.shared.makeServer(token: "secret")
        defer { FakeRegistry.shared.remove(port: server.port) }
        let storeA = try await memoryStore("Alpha")
        let storeB = try await memoryStore("Beta")
        let interval = DateInterval(start: base, end: base.addingTimeInterval(3600))

        var projectsA = try await storeA.projects()
        projectsA[0].patterns.append("alpha-edit")
        try await storeA.saveProjects(projectsA)
        try await storeA.replaceEvidence([evidence("commitA", start: base.addingTimeInterval(10), machine: "Alpha",
                                                   detail: "from A")],
                                         kinds: [.commit], in: interval)
        let correctionA = Correction(start: base.addingTimeInterval(100), end: base.addingTimeInterval(200),
                                     code: "ORCH")
        try await storeA.save(correctionA)

        var projectsB = try await storeB.projects()
        projectsB[1].patterns.append("beta-edit")
        try await storeB.saveProjects(projectsB)
        try await storeB.replaceEvidence([evidence("promptB", kind: .prompt, start: base.addingTimeInterval(20),
                                                   machine: "Beta", detail: "from B")],
                                         kinds: [.prompt], in: interval)
        let correctionB = Correction(start: base.addingTimeInterval(300), end: base.addingTimeInterval(400),
                                     code: "ELM")
        try await storeB.save(correctionB)

        let clientA = SyncClient(store: storeA, server: server.baseURL, token: "secret", session: fakeSession())
        let clientB = SyncClient(store: storeB, server: server.baseURL, token: "secret", session: fakeSession())
        _ = try await clientA.sync()
        let reportB = try await clientB.sync()
        #expect(reportB.pulled > 0)
        #expect(reportB.pushed > 0)
        _ = try await clientA.sync()

        let namesA = try await storeA.projects().map(\.name)
        let namesB = try await storeB.projects().map(\.name)
        #expect(namesA == namesB)
        let pA = try await storeA.projects()
        #expect(pA.first { $0.name == "LARK" }?.patterns.contains("alpha-edit") ?? false)
        #expect(pA.first { $0.name == "ORCH" }?.patterns.contains("beta-edit") ?? false)
        let check37 = Set(try await storeA.evidence(in: interval).map(\.id))
        #expect(check37 == ["commitA", "promptB"])
        let check36 = Set(try await storeB.evidence(in: interval).map(\.id))
        #expect(check36 == ["commitA", "promptB"])
        let check35 = Set(try await storeA.corrections(in: interval).map(\.id))
        #expect(check35 == [correctionA.id, correctionB.id])
        let check34 = Set(try await storeB.corrections(in: interval).map(\.id))
        #expect(check34 == [correctionA.id, correctionB.id])
        let check33 = try await storeA.pendingRecords(limit: 500).isEmpty
        #expect(check33)
        let check32 = try await storeB.pendingRecords(limit: 500).isEmpty
        #expect(check32)

        // Reordering propagates.
        var reordered = try await storeA.projects()
        reordered.swapAt(0, 1)
        try await storeA.saveProjects(reordered)
        _ = try await clientA.sync()
        _ = try await clientB.sync()
        let check31 = try await storeA.projects().map(\.name)
        #expect(check31 == reordered.map(\.name))
        let check30 = try await storeB.projects().map(\.name)
        #expect(check30 == reordered.map(\.name))

        // Same field edited on both Macs: the later edit wins on both.
        var editA = try await storeA.projects()
        let indexA = try #require(editA.firstIndex { $0.name == "LARK" })
        editA[indexA].patterns = ["fromA"]
        try await storeA.saveProjects(editA)
        _ = try await clientA.sync()
        _ = try await clientB.sync()
        var editB = try await storeB.projects()
        let indexB = try #require(editB.firstIndex { $0.name == "LARK" })
        editB[indexB].patterns = ["fromB"]
        try await storeB.saveProjects(editB)
        _ = try await clientB.sync()
        _ = try await clientA.sync()
        let patternA = try await storeA.projects().first { $0.name == "LARK" }?.patterns
        let patternB = try await storeB.projects().first { $0.name == "LARK" }?.patterns
        #expect(patternA == ["fromB"])
        #expect(patternB == ["fromB"])

        // Delete and correction removal propagate.
        var withoutLARK = try await storeA.projects()
        withoutLARK.removeAll { $0.name == "LARK" }
        try await storeA.saveProjects(withoutLARK)
        try await storeA.deleteCorrection(correctionA.id)
        _ = try await clientA.sync()
        _ = try await clientB.sync()
        let afterA = try await storeA.projects()
        let afterB = try await storeB.projects()
        #expect(afterA == afterB)
        #expect(!(afterA.contains { $0.name == "LARK" }))
        let check29 = try await storeA.corrections(in: interval).map(\.id)
        #expect(check29 == [correctionB.id])
        let check28 = try await storeB.corrections(in: interval).map(\.id)
        #expect(check28 == [correctionB.id])
        _ = try await clientA.sync()
        _ = try await clientB.sync()
        let check27 = try await storeA.projects().contains { $0.name == "LARK" }
        #expect(!(check27))
        let check26 = try await storeA.pendingRecords(limit: 500).isEmpty
        #expect(check26)
        let check25 = try await storeB.pendingRecords(limit: 500).isEmpty
        #expect(check25)
    }

    @Test func testSharedEvidenceDoesNotPingPong() async throws {
        let server = FakeRegistry.shared.makeServer(token: "secret")
        defer { FakeRegistry.shared.remove(port: server.port) }
        let storeA = try await memoryStore("Alpha")
        let storeB = try await memoryStore("Beta")
        let interval = DateInterval(start: base, end: base.addingTimeInterval(3600))

        try await storeA.replaceEvidence([
            evidence("shared", kind: .call, start: base.addingTimeInterval(5), machine: "Alpha", detail: "A detail"),
        ], kinds: [.call], in: interval)
        let clientA = SyncClient(store: storeA, server: server.baseURL, token: "secret", session: fakeSession())
        let clientB = SyncClient(store: storeB, server: server.baseURL, token: "secret", session: fakeSession())
        let reportA = try await clientA.sync()
        #expect(reportA.pushed == 1)
        let reportB1 = try await clientB.sync()
        #expect(reportB1.pulled == 1)

        let before = server.stored("evidence", "shared")
        #expect(before?.machine == "Alpha")
        let check24 = try await storeB.evidence(in: interval).first?.localDetail
        #expect(check24 == nil)
        try await storeB.replaceEvidence([
            evidence("shared", kind: .call, start: base.addingTimeInterval(5), machine: "Beta", detail: "B detail"),
        ], kinds: [.call], in: interval)
        let check23 = try await storeB.pendingRecords(limit: 100).isEmpty
        #expect(check23)
        let onB = try await storeB.evidence(in: interval)
        #expect(onB.first?.machine == "Alpha")
        #expect(onB.first?.localDetail == "B detail")

        let reportB2 = try await clientB.sync()
        #expect(reportB2.pushed == 0)
        let afterB = server.stored("evidence", "shared")
        #expect(afterB?.machine == before?.machine)
        #expect(afterB?.updatedAt == before?.updatedAt)

        let reportA2 = try await clientA.sync()
        #expect(reportA2.pushed == 0)
        let onA = try await storeA.evidence(in: interval)
        #expect(onA.first?.machine == "Alpha")
        #expect(onA.first?.localDetail == "A detail")
        let reportB3 = try await clientB.sync()
        #expect(reportB3.pushed == 0)
        #expect(server.stored("evidence", "shared")?.updatedAt == before?.updatedAt)
    }

    @Test func testClockSkewLocalEditWinsOverFutureRecord() async throws {
        let server = FakeRegistry.shared.makeServer(token: "secret")
        defer { FakeRegistry.shared.remove(port: server.port) }
        let future = Date(timeIntervalSince1970: 4_102_444_800)
        server.seed(SyncRecord(table: "codes", id: "FUTURE", updatedAt: future, machine: "Alpha",
                               body: codeBody(order: 100, code: "FUTURE", name: "Future")))

        let store = try await memoryStore("Beta")
        let client = SyncClient(store: store, server: server.baseURL, token: "secret", session: fakeSession())
        let pull = try await client.sync()
        #expect(pull.pulled == 1)
        let check22 = try await store.codes().contains { $0.code == "FUTURE" }
        #expect(check22)
        let check21 = try await store.pendingRecords(limit: 100).isEmpty
        #expect(check21)

        var codes = try await store.codes()
        let index = try #require(codes.firstIndex { $0.code == "FUTURE" })
        codes[index].name = "Edited by B"
        try await store.saveCodes(codes)
        let pending = try await store.pendingRecords(limit: 100)
        #expect(pending.map(\.id) == ["FUTURE"])
        #expect(pending[0].updatedAt > future)

        let push = try await client.sync()
        #expect(push.pushed == 1)
        let stored = server.stored("codes", "FUTURE")
        #expect(stored?.machine == "Beta")
        let storedDate = try #require(stored?.updatedAt)
        #expect(storedDate > future)
        let check20 = try await store.pendingRecords(limit: 100).isEmpty
        #expect(check20)
    }

    // MARK: - Failures and replaced server database

    @Test func testFailedSyncPartWayResumes() async throws {
        let server = FakeRegistry.shared.makeServer(token: "secret")
        defer { FakeRegistry.shared.remove(port: server.port) }
        let interval = DateInterval(start: base, end: base.addingTimeInterval(3600))
        let storeA = try await memoryStore("Alpha")
        var items: [Evidence] = []
        for index in 0..<5 {
            items.append(evidence("r\(index)", start: base.addingTimeInterval(Double(index * 10)), machine: "Alpha"))
        }
        try await storeA.replaceEvidence(items, kinds: [.commit], in: interval)
        let clientA = SyncClient(store: storeA, server: server.baseURL, token: "secret", session: fakeSession())
        _ = try await clientA.sync()

        let storeB = try await memoryStore("Beta")
        let clientB = SyncClient(store: storeB, server: server.baseURL, token: "secret", session: fakeSession())
        server.setPullLimitOverride(2)
        server.clearRequests()
        server.failNetwork(onRequests: [2])
        await expectError(clientB, .unreachable)
        let partial = try await storeB.evidence(in: interval)
        #expect(partial.count == 2)
        let partialState = try await storeB.syncState()
        #expect(partialState.cursor == 2)
        #expect(partialState.store != nil)

        server.clearFailures()
        server.clearRequests()
        let resumed = try await clientB.sync()
        #expect(resumed.pulled == 3)
        #expect(resumed.pushed == 0)
        #expect(server.requests.first?.query["since"] == "2")
        let check19 = Set(try await storeB.evidence(in: interval).map(\.id))
        #expect(check19 == Set((0..<5).map { "r\($0)" }))

        // A push that fails leaves the outbox intact for the next call.
        let storeC = try await memoryStore("Gamma")
        try await storeC.replaceEvidence([
            evidence("c1", start: base.addingTimeInterval(100), machine: "Gamma"),
            evidence("c2", start: base.addingTimeInterval(110), machine: "Gamma"),
        ], kinds: [.commit], in: interval)
        let clientC = SyncClient(store: storeC, server: server.baseURL, token: "secret", session: fakeSession())
        server.setPullLimitOverride(nil)
        server.clearRequests()
        server.failNetwork(onRequests: [2])
        await expectError(clientC, .unreachable)
        let check18 = try await storeC.pendingRecords(limit: 100).count
        #expect(check18 == 2)
        server.clearFailures()
        let pushed = try await clientC.sync()
        #expect(pushed.pushed == 2)
        let check17 = try await storeC.pendingRecords(limit: 100).isEmpty
        #expect(check17)
        #expect(server.recordCount == 7)
    }

    @Test func testReplacedServerDatabaseResetsCursorAndRequeuesEverything() async throws {
        let server = FakeRegistry.shared.makeServer(token: "secret")
        defer { FakeRegistry.shared.remove(port: server.port) }
        let interval = DateInterval(start: base, end: base.addingTimeInterval(3600))
        let storeA = try await memoryStore("Alpha")
        let storeB = try await memoryStore("Beta")
        let clientA = SyncClient(store: storeA, server: server.baseURL, token: "secret", session: fakeSession())
        let clientB = SyncClient(store: storeB, server: server.baseURL, token: "secret", session: fakeSession())

        try await storeA.replaceEvidence([evidence("shared", start: base.addingTimeInterval(10), machine: "Alpha")],
                                         kinds: [.commit], in: interval)
        var projects = try await storeA.projects()
        projects[0].patterns.append("custom")
        try await storeA.saveProjects(projects)
        let correction = Correction(start: base.addingTimeInterval(20), end: base.addingTimeInterval(30), code: "ORCH")
        try await storeA.save(correction)
        _ = try await clientA.sync()
        _ = try await clientB.sync()
        _ = try await clientA.sync()
        let oldState = try await storeA.syncState()
        #expect(oldState.store != nil)
        #expect(oldState.cursor > 0)

        server.replaceStore(newID: "store-fresh")
        let replacedA = try await clientA.sync()
        #expect(replacedA.pushed > 0)
        #expect(server.storeIdentifier == "store-fresh")
        #expect(server.stored("evidence", "shared")?.machine == "Alpha")
        #expect(server.stored("corrections", correction.id.uuidString) != nil)
        let newState = try await storeA.syncState()
        #expect(newState.store == "store-fresh")
        #expect(newState.store != oldState.store)
        let check16 = try await storeA.pendingRecords(limit: 1000).isEmpty
        #expect(check16)

        let replacedB = try await clientB.sync()
        #expect(replacedB.pulled > 0)
        let check15 = try await storeB.syncState().store
        #expect(check15 == "store-fresh")
        let check14 = Set(try await storeB.evidence(in: interval).map(\.id))
        #expect(check14 == ["shared"])
        let check13 = try await storeB.corrections(in: interval)
        #expect(check13 == [correction])
        let check12 = try await storeB.projects().first { $0.name == "LARK" }?.patterns.contains("custom") ?? false
        #expect(check12)
        let check10 = try await storeB.projects().count
        let check11 = try await storeA.projects().count
        #expect(check10 == check11)
        let check9 = try await storeB.pendingRecords(limit: 1000).isEmpty
        #expect(check9)
    }

    @Test func testARefusedRecordDoesNotHoldUpTheOthers() async throws {
        let server = FakeRegistry.shared.makeServer(token: "secret")
        defer { FakeRegistry.shared.remove(port: server.port) }
        let store = try await memoryStore("Alpha")
        let interval = DateInterval(start: base, end: base.addingTimeInterval(3600))
        var items = (0..<9).map { evidence("ok\($0)", start: base.addingTimeInterval(Double($0)), machine: "Alpha") }
        items.insert(Evidence(id: "long", kind: .commit, start: base, project: String(repeating: "x", count: 501),
                              machine: "Alpha"), at: 4)
        try await store.replaceEvidence(items, kinds: [.commit], in: interval)
        let client = SyncClient(store: store, server: server.baseURL, token: "secret", session: fakeSession())
        await expectError(client, .rejected("1 item could not be synced: record 0: string too long"))
        let left = try await store.pendingRecords(limit: 100)
        #expect(left.map(\.id) == ["long"])
        #expect(server.stored("evidence", "ok8") != nil)
        #expect(server.stored("evidence", "long") == nil)
    }

    @Test func testAServiceReplacedBetweenPullAndPushStartsOver() async throws {
        let server = FakeRegistry.shared.makeServer(token: "secret")
        defer { FakeRegistry.shared.remove(port: server.port) }
        let store = try await memoryStore("Alpha")
        let interval = DateInterval(start: base, end: base.addingTimeInterval(3600))
        let client = SyncClient(store: store, server: server.baseURL, token: "secret", session: fakeSession())
        try await store.replaceEvidence([evidence("one", start: base, machine: "Alpha")], kinds: [.commit], in: interval)
        _ = try await client.sync()
        let old = try await store.syncState()

        // The pull still sees the old database; the push reply comes from the new one.
        try await store.replaceEvidence([evidence("two", start: base, machine: "Alpha")], kinds: [.commit],
                                        in: interval, keepingMissing: true)
        let oldStore = try #require(old.store)
        server.enqueueForced(FakeHTTPResponse(status: 200, body: Data(
            #"{"records":[],"seq":\#(old.cursor),"more":false,"store":"\#(oldStore)"}"#.utf8)))
        server.replaceStore(newID: "store-fresh")
        _ = try await client.sync()
        let state = try await store.syncState()
        #expect(state.store == "store-fresh")
        #expect(server.stored("evidence", "one") != nil)
        #expect(server.stored("evidence", "two") != nil)
        let left = try await store.pendingRecords(limit: 100)
        #expect(left.isEmpty)
    }

    // MARK: - Real service

    private static let evidenceWireFields: Set<String> = [
        "id", "kind", "start", "end", "project", "machine", "app",
    ]

    private func checkDatabasePrivacy(path: String, canaries: [String], requireWAL: Bool = false) throws {
        for suffix in ["", "-wal", "-shm"] {
            let file = path + suffix
            let required = suffix.isEmpty || (requireWAL && suffix == "-wal")
            guard required || FileManager.default.fileExists(atPath: file) else { continue }
            let bytes = try Data(contentsOf: URL(fileURLWithPath: file))
            expectCanariesAbsent(bytes, canaries: canaries, source: file)
        }
    }

    private func expectCanariesAbsent(_ data: Data, canaries: [String], source: String) {
        for canary in canaries {
            #expect(data.range(of: Data(canary.utf8)) == nil,
                    "synthetic localDetail canary leaked into \(source)")
        }
    }

    @Test func testRealServiceTwoWaySyncAndReplacedDatabase() async throws {
        let token = "test-token-\(UUID().uuidString)"
        let port = try freeLocalPort()
        var server: RunningServer? = try RunningServer(port: port, token: token, tempDir: root, name: "hours")
        try await server?.waitUntilReady()
        defer { server?.stop() }

        let storeA = try await fileStore("a", machine: "Alpha")
        let storeB = try await fileStore("b", machine: "Beta")
        let interval = DateInterval(start: base, end: base.addingTimeInterval(3600))
        try await storeA.replaceEvidence([
            evidence("real-e1", start: base.addingTimeInterval(10), machine: "Alpha",
                     detail: "private real subject 98765"),
            evidence("real-e2", kind: .call, start: base.addingTimeInterval(60), machine: "Alpha",
                     detail: "private call title 54321"),
        ], kinds: [.commit, .call], in: interval)
        let correction = Correction(start: base.addingTimeInterval(100), end: base.addingTimeInterval(200),
                                   code: "ORCH")
        try await storeA.save(correction)
        var projects = try await storeA.projects()
        projects[0].patterns.append("real-edit")
        try await storeA.saveProjects(projects)

        let serverURL = try #require(server?.url)
        let sessionA = recordingSession()
        let sessionB = recordingSession()
        let clientA = SyncClient(store: storeA, server: serverURL, token: token, session: sessionA)
        let clientB = SyncClient(store: storeB, server: serverURL, token: token, session: sessionB)

        let reportA = try await clientA.sync()
        #expect(reportA.pushed > 0)
        let reportB = try await clientB.sync()
        #expect(reportB.pulled > 0)
        let check8 = try await storeB.evidence(in: interval).count
        #expect(check8 == 2)
        let check7 = try await storeB.evidence(in: interval).allSatisfy { $0.localDetail == nil }
        #expect(check7)
        let check6 = try await storeA.evidence(in: interval).first { $0.id == "real-e1" }?.localDetail
        #expect(check6 == "private real subject 98765")
        let check5 = try await storeB.corrections(in: interval)
        #expect(check5 == [correction])
        let check4 = try await storeB.projects().first { $0.name == "LARK" }?.patterns.contains("real-edit") ?? false
        #expect(check4)

        let bodies = RecordingState.shared.recordedBodies
        #expect(!(bodies.isEmpty))
        let allText = bodies.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
        #expect(!(allText.contains("localDetail")))
        #expect(!(allText.contains("private real subject 98765")))
        #expect(!(allText.contains("private call title 54321")))
        #expect(allText.contains(#""start":"20"#))

        let stateA = try await storeA.syncState()
        let stateB = try await storeB.syncState()
        #expect(stateA.store != nil)
        #expect(stateA.store == stateB.store)

        let wrong = SyncClient(store: storeA, server: serverURL, token: "wrong-token", session: sessionA)
        await expectError(wrong, .unauthorized)

        // Replace the service database: the store ID changes and the client starts over.
        server?.stop()
        server = nil
        RecordingState.shared.clear()
        let newServer = try RunningServer(port: port, token: token, tempDir: root, name: "hours-replaced")
        server = newServer
        try await newServer.waitUntilReady()

        let newClientA = SyncClient(store: storeA, server: newServer.url, token: token, session: sessionA)
        let newClientB = SyncClient(store: storeB, server: newServer.url, token: token, session: sessionB)
        let replacedA = try await newClientA.sync()
        #expect(replacedA.pushed > 0)
        let replacedStateA = try await storeA.syncState()
        #expect(replacedStateA.store != nil)
        #expect(replacedStateA.store != stateA.store)

        let replacedB = try await newClientB.sync()
        #expect(replacedB.pulled > 0)
        let check3 = Set(try await storeB.evidence(in: interval).map(\.id))
        #expect(check3 == ["real-e1", "real-e2"])
        let check2 = try await storeB.corrections(in: interval)
        #expect(check2 == [correction])
        let replacedProject = try await storeB.projects().first { $0.name == "LARK" }?.patterns.contains("real-edit") ?? false
        #expect(replacedProject)
        let replacedStore = try await storeB.syncState().store
        #expect(replacedStore == replacedStateA.store)
        let replacedClean = try await storeB.evidence(in: interval).allSatisfy { $0.localDetail == nil }
        #expect(replacedClean)
        let replacedBodies = RecordingState.shared.recordedBodies
        #expect(!(replacedBodies.isEmpty))
        let replacedText = replacedBodies.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
        #expect(!(replacedText.isEmpty))
        #expect(!(replacedText.contains("localDetail")))
        #expect(!(replacedText.contains("private real subject 98765")))
    }

    @Test func testPrivacyBoundaryForEveryEvidenceKindThroughRealService() async throws {
        let token = "test-token-\(UUID().uuidString)"
        let server = try RunningServer(port: freeLocalPort(), token: token, tempDir: root, name: "privacy-server")
        defer { server.stop() }
        try await server.waitUntilReady()

        let origin = try await fileStore("origin", machine: "Alpha")
        let peer = try await fileStore("peer", machine: "Beta")
        let kinds = Evidence.Kind.allCases
        let interval = DateInterval(start: base, duration: Double(kinds.count) * 60)
        let items = kinds.enumerated().map { index, kind in
            let start = base.addingTimeInterval(Double(index) * 60)
            return Evidence(id: "privacy-\(kind.rawValue)", kind: kind, start: start,
                            end: start.addingTimeInterval(30), project: kind == .appFocus ? nil : "ORCH",
                            machine: "Alpha", app: kind == .appFocus ? "com.example.privacyapp" : nil,
                            localDetail: "LOCAL-DETAIL-\(kind.rawValue)-\(UUID().uuidString)")
        }
        let canaries = items.compactMap(\.localDetail)
        try #require(canaries.count == kinds.count)
        try await origin.replaceEvidence(items, kinds: Set(kinds), in: interval)

        let sender = SyncClient(store: origin, server: server.url, token: token, session: recordingSession())
        let receiver = SyncClient(store: peer, server: server.url, token: token, session: recordingSession())
        let sent = try await sender.sync()
        let received = try await receiver.sync()
        #expect(sent.pushed == kinds.count)
        #expect(received.pulled == kinds.count)

        var wireIDs: Set<String> = []
        for body in RecordingState.shared.recordedBodies where !body.isEmpty {
            expectCanariesAbsent(body, canaries: canaries, source: "sync request bytes")
            #expect(body.range(of: Data("localDetail".utf8)) == nil)
            let json = try #require(try JSONSerialization.jsonObject(with: body) as? [String: Any])
            let records = try #require(json["records"] as? [[String: Any]])
            for record in records where (record["table"] as? String) == "evidence" {
                let fields = try #require(record["body"] as? [String: Any])
                #expect(Set(fields.keys).isSubset(of: Self.evidenceWireFields))
                wireIDs.insert(try #require(fields["id"] as? String))
            }
        }
        #expect(wireIDs == Set(items.map(\.id)))

        let localItems = try await origin.evidence(in: interval)
        let peerItems = try await peer.evidence(in: interval)
        #expect(Set(localItems) == Set(items))
        #expect(Set(peerItems) == Set(items.map(\.forSync)))
        #expect(peerItems.allSatisfy { $0.localDetail == nil })
        try checkDatabasePrivacy(path: server.dbPath, canaries: canaries, requireWAL: true)
        try checkDatabasePrivacy(path: root.appendingPathComponent("peer.db").path, canaries: canaries)
    }

    @Test func testProtocolsDropClientCallbacksAfterStopLoading() async throws {
        let fakeClient = RecordingProtocolClient()
        let fakeServer = FakeRegistry.shared.makeServer(token: "secret")
        defer { FakeRegistry.shared.remove(port: fakeServer.port) }
        let fake = FakeURLProtocol(
            request: URLRequest(url: fakeServer.baseURL.appendingPathComponent("v1/health")),
            cachedResponse: nil,
            client: fakeClient
        )
        fake.onBeforeHandle = { [weak fake] in fake?.stopLoading() }
        fake.startLoading()

        let recordingClient = RecordingProtocolClient()
        let recording = RecordingURLProtocol(
            request: URLRequest(url: URL(string: "http://127.0.0.1:1/")!),
            cachedResponse: nil,
            client: recordingClient
        )
        recording.onForwardStarted = { [weak recording] in recording?.stopLoading() }
        recording.startLoading()

        try await Task.sleep(for: .milliseconds(500))
        #expect(fakeClient.callbackCount == 0)
        #expect(recordingClient.callbackCount == 0)
    }

    @Test func testServerUsesVenvOnlyWhenPythonMatchesPin() throws {
        let testsDir = root.appendingPathComponent("python-pin", isDirectory: true)
        let venvPython = testsDir.appendingPathComponent(".venv/bin/python")
        try FileManager.default.createDirectory(at: venvPython.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try "3.15.3\n".write(to: testsDir.appendingPathComponent(".python-version"),
                             atomically: true, encoding: .utf8)
        let serverArguments = ["server/hours_server.py", "--port", "1234"]

        func installPython(reporting version: String) throws {
            try "#!/bin/sh\nprintf '%s\\n' 'Python \(version)'\n".write(
                to: venvPython, atomically: true, encoding: .utf8
            )
            try FileManager.default.setAttributes([.posixPermissions: 0o755],
                                                  ofItemAtPath: venvPython.path)
        }

        try installPython(reporting: "3.15.2")
        let stale = RunningServer.pythonInvocation(testsDir: testsDir,
                                                   serverArguments: serverArguments)
        #expect(stale.executableURL.path == "/usr/bin/env")
        #expect(stale.arguments == ["uv", "run", "python"] + serverArguments)

        try installPython(reporting: "3.15.3")
        let current = RunningServer.pythonInvocation(testsDir: testsDir,
                                                     serverArguments: serverArguments)
        #expect(current.executableURL == venvPython)
        #expect(current.arguments == serverArguments)
    }
}

private func isoString(_ date: Date) -> String {
    let ms = Int64((date.timeIntervalSince1970 * 1000).rounded())
    let normalized = Date(timeIntervalSince1970: Double(ms) / 1000)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
    let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: normalized)
    let fraction = ((ms % 1000) + 1000) % 1000
    return String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ",
                  parts.year ?? 0, parts.month ?? 0, parts.day ?? 0,
                  parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0, fraction)
}
