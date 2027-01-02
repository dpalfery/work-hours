import Foundation
import HoursStore

struct FakeLoggedRequest: Sendable {
    let method: String
    let path: String
    let query: [String: String]
    let authorization: String?
    let body: Data
}

struct FakeHTTPResponse: Sendable {
    var status: Int
    var headers: [String: String] = [:]
    var body: Data = Data()
}

enum FakeHandleResult: Sendable {
    case response(FakeHTTPResponse)
    case networkFailure
}

final class FakeRegistry: @unchecked Sendable {
    static let shared = FakeRegistry()
    private let lock = NSLock()
    private var servers: [Int: FakeServer] = [:]
    private var nextPort = 39_100

    func makeServer(token: String) -> FakeServer {
        lock.lock()
        let port = nextPort
        nextPort += 1
        let server = FakeServer(port: port, token: token)
        servers[port] = server
        lock.unlock()
        return server
    }

    func server(for port: Int) -> FakeServer? {
        lock.lock()
        defer { lock.unlock() }
        return servers[port]
    }

    func remove(port: Int) {
        lock.lock()
        servers.removeValue(forKey: port)
        lock.unlock()
    }
}

final class FakeServer: @unchecked Sendable {
    private struct Row {
        var record: SyncRecord
        var updatedMs: Int64
        var seq: Int
    }

    private struct Reply: Encodable {
        var records: [SyncRecord]
        var seq: Int
        var more: Bool
        var store: String
    }

    private struct PushReply: Encodable {
        var accepted: Int
        var ignored: Int
        var seq: Int
        var store: String
    }

    private struct PushIn: Decodable {
        var records: [SyncRecord]
    }

    private struct ErrorOut: Encodable {
        var error: String
    }

    let port: Int
    let token: String
    private let lock = NSLock()
    private var storeID: String
    private var rows: [String: Row] = [:]
    private var lastSeq = 0
    private var log: [FakeLoggedRequest] = []
    private var requestNumber = 0
    private var networkFailures: Set<Int> = []
    private var forced: [FakeHTTPResponse] = []
    private var redirectOnce: String?
    private var limitOverride: Int?
    private var rejectedTables: Set<String> = []

    init(port: Int, token: String) {
        self.port = port
        self.token = token
        self.storeID = "store-" + UUID().uuidString
    }

    var baseURL: URL { URL(string: "http://127.0.0.1:\(port)")! }

    private func key(_ table: String, _ id: String) -> String { table + "\u{1f}" + id }

    private func encode<T: Encodable>(_ value: T) -> Data {
        (try? JSONEncoder().encode(value)) ?? Data()
    }

    private func error(_ status: Int, _ message: String) -> FakeHTTPResponse {
        FakeHTTPResponse(status: status, headers: ["Content-Type": "application/json"],
                         body: encode(ErrorOut(error: message)))
    }

    func handle(_ request: URLRequest, body: Data) -> FakeHandleResult {
        let url = request.url
        var query: [String: String] = [:]
        if let components = url.flatMap({ URLComponents(url: $0, resolvingAgainstBaseURL: false) }) {
            for item in components.queryItems ?? [] {
                query[item.name] = item.value ?? ""
            }
        }
        let logged = FakeLoggedRequest(method: request.httpMethod ?? "GET", path: url?.path ?? "",
                                       query: query, authorization: request.value(forHTTPHeaderField: "Authorization"),
                                       body: body)
        lock.lock()
        requestNumber += 1
        let thisNumber = requestNumber
        log.append(logged)
        if networkFailures.remove(thisNumber) != nil {
            lock.unlock()
            return .networkFailure
        }
        if let target = redirectOnce {
            redirectOnce = nil
            lock.unlock()
            return .response(FakeHTTPResponse(status: 302, headers: ["Location": target]))
        }
        if !forced.isEmpty {
            let response = forced.removeFirst()
            lock.unlock()
            return .response(response)
        }
        let result = process(request, body: body, url: url, logged: logged)
        lock.unlock()
        return result
    }

    private func process(_ request: URLRequest, body: Data, url: URL?, logged: FakeLoggedRequest) -> FakeHandleResult {
        let method = logged.method
        let path = logged.path
        if method == "GET", path.hasSuffix("/v1/health") {
            return .response(FakeHTTPResponse(status: 200, headers: ["Content-Type": "application/json"],
                                              body: Data("{\"ok\":true}".utf8)))
        }
        guard logged.authorization == "Bearer \(token)" else {
            return .response(error(401, "unauthorized"))
        }
        if method == "GET", path.hasSuffix("/v1/pull") {
            let since = Int(logged.query["since"] ?? "0") ?? 0
            var requested = Int(logged.query["limit"] ?? "2000") ?? 2000
            if let override = limitOverride { requested = min(requested, override) }
            requested = max(1, min(requested, 2000))
            let all = rows.values.filter { $0.seq > since }.sorted { $0.seq < $1.seq }
            let selected = Array(all.prefix(requested))
            let more = all.count > selected.count
            let seq = selected.last?.seq ?? since
            let reply = Reply(records: selected.map(\.record), seq: seq, more: more, store: storeID)
            return .response(FakeHTTPResponse(status: 200, headers: ["Content-Type": "application/json"],
                                              body: encode(reply)))
        }
        if method == "POST", path.hasSuffix("/v1/push") {
            guard let incoming = try? JSONDecoder().decode(PushIn.self, from: body) else {
                return .response(error(400, "invalid JSON"))
            }
            for (index, record) in incoming.records.enumerated() {
                if rejectedTables.contains(record.table) || !SyncRecord.tables.contains(record.table) {
                    return .response(error(422, "record \(index): unknown table"))
                }
                if record.deleted {
                    if record.body != nil { return .response(error(422, "record \(index): body must be null")) }
                } else {
                    guard let recordBody = record.body else {
                        return .response(error(422, "record \(index): body must be an object"))
                    }
                    if record.table == "evidence" {
                        guard case .object(let object) = recordBody else {
                            return .response(error(422, "record \(index): body must be an object"))
                        }
                        let allowed: Set<String> = ["id", "kind", "start", "end", "project", "machine", "app"]
                        for (field, value) in object {
                            if !allowed.contains(field) {
                                return .response(error(422, "record \(index): evidence field not allowed"))
                            }
                            if case .string(let text) = value {
                                if text.count > 500 { return .response(error(422, "record \(index): string too long")) }
                            } else if case .null = value {
                                continue
                            } else {
                                return .response(error(422, "record \(index): value must be a string or null"))
                            }
                        }
                    }
                }
            }
            var accepted = 0
            var ignored = 0
            for record in incoming.records {
                let ms = Int64((record.updatedAt.timeIntervalSince1970 * 1000).rounded())
                let k = key(record.table, record.id)
                if let existing = rows[k] {
                    if ms < existing.updatedMs { ignored += 1; continue }
                    if ms == existing.updatedMs, record.machine <= existing.record.machine {
                        ignored += 1
                        continue
                    }
                }
                lastSeq += 1
                rows[k] = Row(record: record, updatedMs: ms, seq: lastSeq)
                accepted += 1
            }
            let reply = PushReply(accepted: accepted, ignored: ignored, seq: lastSeq, store: storeID)
            return .response(FakeHTTPResponse(status: 200, headers: ["Content-Type": "application/json"],
                                              body: encode(reply)))
        }
        return .response(error(404, "not found"))
    }

    // MARK: - Test controls and inspection

    func setPullLimitOverride(_ limit: Int?) {
        lock.lock(); limitOverride = limit; lock.unlock()
    }

    /// Simulates an older service that does not know these tables.
    func rejectTables(_ tables: Set<String>) {
        lock.lock(); rejectedTables = tables; lock.unlock()
    }

    func failNetwork(onRequests numbers: Set<Int>) {
        lock.lock(); networkFailures = numbers; lock.unlock()
    }

    func clearFailures() {
        lock.lock(); networkFailures.removeAll(); forced.removeAll(); lock.unlock()
    }

    func enqueueForced(_ response: FakeHTTPResponse) {
        lock.lock(); forced.append(response); lock.unlock()
    }

    func redirectOnce(to target: String) {
        lock.lock(); redirectOnce = target; lock.unlock()
    }

    func replaceStore(newID: String = "store-" + UUID().uuidString) {
        lock.lock()
        storeID = newID
        rows.removeAll()
        lastSeq = 0
        lock.unlock()
    }

    func seed(_ record: SyncRecord) {
        lock.lock()
        let ms = Int64((record.updatedAt.timeIntervalSince1970 * 1000).rounded())
        lastSeq += 1
        rows[key(record.table, record.id)] = Row(record: record, updatedMs: ms, seq: lastSeq)
        lock.unlock()
    }

    var storeIdentifier: String {
        lock.lock(); defer { lock.unlock() }; return storeID
    }

    var requests: [FakeLoggedRequest] {
        lock.lock(); defer { lock.unlock() }; return log
    }

    func clearRequests() {
        lock.lock(); log.removeAll(); requestNumber = 0; lock.unlock()
    }

    var recordCount: Int {
        lock.lock(); defer { lock.unlock() }; return rows.count
    }

    func stored(_ table: String, _ id: String) -> SyncRecord? {
        lock.lock(); defer { lock.unlock() }; return rows[key(table, id)]?.record
    }

    func storedIDs(_ table: String) -> Set<String> {
        lock.lock(); defer { lock.unlock() }
        var ids = Set<String>()
        for row in rows.values where row.record.table == table { ids.insert(row.record.id) }
        return ids
    }
}

final class FakeURLProtocol: URLProtocol, @unchecked Sendable {
    private let loadQueue = DispatchQueue(label: "work-hours.fake-url-protocol")
    private let stateLock = NSLock()
    private var stopped = false
    /// Test seam between the early stop check and response handling.
    var onBeforeHandle: (@Sendable () -> Void)?

    override class func canInit(with request: URLRequest) -> Bool {
        guard let port = request.url?.port else { return false }
        return FakeRegistry.shared.server(for: port) != nil
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let port = request.url?.port, let server = FakeRegistry.shared.server(for: port) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        // URLSession exposes a large upload body as httpBodyStream. Its bytes are
        // not available until startLoading returns, so reading it synchronously
        // here can deadlock the protocol callback thread.
        let request = request
        loadQueue.async { [self] in
            let body = RequestBody.read(request)
            guard !isStopped else { return }
            onBeforeHandle?()
            deliver(server.handle(request, body: body), for: request)
        }
    }

    private func deliver(_ result: FakeHandleResult, for request: URLRequest) {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard !stopped, let client else { return }
        switch result {
        case .networkFailure:
            client.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
        case .response(let response):
            guard let url = request.url,
                  let http = HTTPURLResponse(url: url, statusCode: response.status,
                                             httpVersion: "HTTP/1.1", headerFields: response.headers) else {
                client.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            client.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
            if !response.body.isEmpty { client.urlProtocol(self, didLoad: response.body) }
            client.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        stateLock.lock()
        stopped = true
        stateLock.unlock()
    }

    private var isStopped: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stopped
    }
}

enum RequestBody {
    static func read(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

func fakeSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [FakeURLProtocol.self]
    return URLSession(configuration: configuration)
}
