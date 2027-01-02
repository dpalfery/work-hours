import Darwin
import Foundation
import HoursStore

public enum SyncError: Error, Sendable, Equatable {
    case unauthorized
    case unreachable
    case rejected(String)
    case badAddress
}

/// The service refused the records themselves, so sending the same ones again cannot work.
private struct RecordsRefused: Error {
    var message: String
}

public struct SyncReport: Sendable, Equatable {
    public var pushed: Int
    public var pulled: Int

    public init(pushed: Int = 0, pulled: Int = 0) {
        self.pushed = pushed
        self.pulled = pulled
    }
}

private struct PullReply: Decodable {
    var records: [SyncRecord]
    var seq: Int
    var more: Bool
    var store: String?
}

private struct PushReply: Decodable {
    var accepted: Int
    var ignored: Int
    var seq: Int
    var store: String?
}

private struct PushBody: Encodable {
    var records: [SyncRecord]
}

private struct ErrorBody: Decodable {
    var error: String
}

private final class RedirectBlocker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public struct SyncClient: Sendable {
    // Tests can inspect the encoded request before URLSession turns large bodies into streams.
    typealias Transport = @Sendable (URLRequest, URLSessionTaskDelegate) async throws -> (Data, URLResponse)

    private static let pageLimit = 2000
    private static let maxPushBytes = 7_900_000

    private let store: HoursStore
    private let server: URL
    private let token: String
    private let transport: Transport

    public init(store: HoursStore, server: URL, token: String, session: URLSession = .shared) {
        self.init(store: store, server: server, token: token) { request, delegate in
            try await session.data(for: request, delegate: delegate)
        }
    }

    init(store: HoursStore, server: URL, token: String, transport: @escaping Transport) {
        self.store = store
        self.server = server
        self.token = token
        self.transport = transport
    }

    public func sync() async throws -> SyncReport {
        try validateServer()
        var report = SyncReport()
        while true {
            if try await onePass(&report) { continue }
            return report
        }
    }

    /// Returns true when the server store changed and the pass must start over.
    private func onePass(_ report: inout SyncReport) async throws -> Bool {
        var state = try await store.syncState()

        // Pull first, in pages.
        while true {
            let request = try makeRequest(path: "pull", query: [
                URLQueryItem(name: "since", value: String(state.cursor)),
                URLQueryItem(name: "limit", value: String(Self.pageLimit)),
            ])
            let data = try await send(request)
            let reply = try decode(PullReply.self, from: data)
            if let remote = reply.store, let saved = state.store, saved != remote {
                try await store.resetForNewStore(remote)
                return true
            }
            try await store.apply(reply.records)
            report.pulled += reply.records.count
            if reply.more, reply.seq <= state.cursor {
                throw SyncError.rejected("The sync service sent the same page twice")
            }
            state.cursor = reply.seq
            if let remote = reply.store { state.store = remote }
            try await store.setSyncState(state)
            if !reply.more { break }
        }

        // Then push local changes, in pages, until nothing is pending.
        // One refused record must not hold up the rest: halve the batch until it stands alone.
        var refused = Set<String>()
        var unsupported = Set<String>()
        var refusal = ""
        while true {
            let pending = try await store.pendingRecords(limit: Self.pageLimit + refused.count + unsupported.count)
                .filter {
                    let key = $0.table + "/" + $0.id
                    return !refused.contains(key) && !unsupported.contains(key)
                }
            if pending.isEmpty { break }
            var queue = Array(try batches(pending).reversed())
            while let batch = queue.popLast() {
                let request = try makePushRequest(records: batch)
                let data: Data
                do {
                    data = try await send(request)
                } catch let error as RecordsRefused {
                    if batch.count == 1 {
                        let key = batch[0].table + "/" + batch[0].id
                        // An older service does not know newer tables; keep the rest syncing.
                        if batch[0].table == "settings", error.message.lowercased().contains("unknown table") {
                            unsupported.insert(key)
                        } else {
                            refused.insert(key)
                            refusal = error.message
                        }
                    } else {
                        let middle = batch.count / 2
                        queue.append(Array(batch[middle...]))
                        queue.append(Array(batch[..<middle]))
                    }
                    continue
                }
                let reply = try decode(PushReply.self, from: data)
                if let remote = reply.store, let saved = state.store, saved != remote {
                    try await store.resetForNewStore(remote)
                    return true
                }
                if state.store == nil, let remote = reply.store {
                    state.store = remote
                    try await store.setSyncState(state)
                }
                try await store.markPushed(batch)
                report.pushed += batch.count
            }
        }
        if !refused.isEmpty {
            throw SyncError.rejected("\(refused.count) \(refused.count == 1 ? "item" : "items") could not be synced: \(refusal)")
        }
        return false
    }

    private func batches(_ records: [SyncRecord]) throws -> [[SyncRecord]] {
        var result: [[SyncRecord]] = []
        var current: [SyncRecord] = []
        var bytes = 0
        for record in records {
            let size = try JSONEncoder().encode(record).count + 1
            if !current.isEmpty, current.count >= Self.pageLimit || bytes + size > Self.maxPushBytes {
                result.append(current)
                current = []
                bytes = 0
            }
            current.append(record)
            bytes += size
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    // MARK: - Requests

    private func validateServer() throws {
        guard let scheme = server.scheme?.lowercased(), let host = server.host, !host.isEmpty else {
            throw SyncError.badAddress
        }
        if scheme == "https" { return }
        if scheme == "http", Self.isLoopback(host) { return }
        throw SyncError.badAddress
    }

    private static func isLoopback(_ host: String) -> Bool {
        if host.lowercased() == "localhost" { return true }
        var ipv4 = in_addr()
        if inet_pton(AF_INET, host, &ipv4) == 1 {
            let value = UInt32(bigEndian: ipv4.s_addr)
            return (value & 0xFF00_0000) == 0x7F00_0000
        }
        var ipv6 = in6_addr()
        if inet_pton(AF_INET6, host, &ipv6) == 1 {
            let isLoopback = withUnsafeBytes(of: &ipv6) { raw in
                let buffer = Array(raw)
                return buffer.count == 16 && buffer[0..<15].allSatisfy { $0 == 0 } && buffer[15] == 1
            }
            return isLoopback
        }
        return false
    }

    private func makeRequest(path: String, query: [URLQueryItem]) throws -> URLRequest {
        guard var components = URLComponents(url: server, resolvingAgainstBaseURL: false) else {
            throw SyncError.badAddress
        }
        var basePath = components.path
        if basePath.hasSuffix("/") { basePath.removeLast() }
        components.path = basePath + "/v1/" + path
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { throw SyncError.badAddress }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 20
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func makePushRequest(records: [SyncRecord]) throws -> URLRequest {
        var request = try makeRequest(path: "push", query: [])
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(PushBody(records: records))
        return request
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await transport(request, RedirectBlocker())
        } catch {
            throw SyncError.unreachable
        }
        guard let http = response as? HTTPURLResponse else { throw SyncError.unreachable }
        if (200..<300).contains(http.statusCode) { return data }
        if http.statusCode == 401 { throw SyncError.unauthorized }
        let message = (try? JSONDecoder().decode(ErrorBody.self, from: data))?.error
        if request.httpMethod == "POST", http.statusCode == 413 || http.statusCode == 422 {
            throw RecordsRefused(message: message ?? "HTTP \(http.statusCode)")
        }
        throw SyncError.rejected(message ?? "HTTP \(http.statusCode)")
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw SyncError.rejected("Invalid response from the sync service")
        }
    }
}
