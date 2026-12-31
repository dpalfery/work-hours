import Foundation
import SQLite3

public struct StoreError: Error, LocalizedError, Sendable, Equatable {
    public let message: String
    public var errorDescription: String? { message }
    public init(_ message: String) { self.message = message }
}

enum SQLValue {
    case null
    case int(Int64)
    case text(String)
}

extension URL {
    var isMemoryDatabase: Bool {
        path == ":memory:" || lastPathComponent == ":memory:" || absoluteString == ":memory:"
            || absoluteString == "file::memory:"
    }
}

/// Minimal SQLite wrapper. All access happens inside `HoursStore`, so one connection is enough.
final class SQLiteDatabase {
    private var handle: OpaquePointer?

    init(url: URL, readOnly: Bool = false) throws {
        let isMemory = url.isMemoryDatabase
        if !isMemory {
            if readOnly {
                guard FileManager.default.fileExists(atPath: url.path) else {
                    throw StoreError("The hours store does not exist.")
                }
            } else {
                let parent = url.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true,
                                                        attributes: [.posixPermissions: 0o700])
                if !FileManager.default.fileExists(atPath: url.path) {
                    FileManager.default.createFile(atPath: url.path, contents: nil,
                                                   attributes: [.posixPermissions: 0o600])
                }
                chmod(url.path, 0o600)
            }
        }
        var opened: OpaquePointer?
        let flags = readOnly
            ? SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX
            : SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        let sqlitePath = isMemory ? ":memory:" : url.path
        let result = sqlite3_open_v2(sqlitePath, &opened, flags, nil)
        guard result == SQLITE_OK, let opened else {
            let text = opened.flatMap { String(cString: sqlite3_errmsg($0)) } ?? "Could not open the database"
            if let opened { sqlite3_close_v2(opened) }
            throw StoreError(text)
        }
        handle = opened
        try execute("PRAGMA busy_timeout = 5000")
        if !readOnly {
            try execute("PRAGMA journal_mode = WAL")
            try execute("PRAGMA synchronous = FULL")
            secureFiles(at: url, isMemory: isMemory)
        }
    }

    deinit {
        if let handle { sqlite3_close_v2(handle) }
    }

    func secureFiles(at url: URL, isMemory: Bool) {
        guard !isMemory else { return }
        for path in [url.path, url.path + "-wal", url.path + "-shm"] {
            if FileManager.default.fileExists(atPath: path) { chmod(path, 0o600) }
        }
    }

    private func message() -> String {
        guard let handle else { return "The database is closed" }
        return String(cString: sqlite3_errmsg(handle))
    }

    func execute(_ sql: String, _ values: [SQLValue] = []) throws {
        let statement = try prepare(sql, values)
        while try statement.step() {}
    }

    func query(_ sql: String, _ values: [SQLValue] = []) throws -> [[SQLValue]] {
        let statement = try prepare(sql, values)
        var rows: [[SQLValue]] = []
        while try statement.step() {
            rows.append(try statement.row())
        }
        return rows
    }

    func scalarInt(_ sql: String, _ values: [SQLValue] = []) throws -> Int64 {
        let rows = try query(sql, values)
        guard let first = rows.first?.first else { return 0 }
        if case .int(let value) = first { return value }
        if case .text(let text) = first { return Int64(text) ?? 0 }
        return 0
    }

    func scalarText(_ sql: String, _ values: [SQLValue] = []) throws -> String? {
        let rows = try query(sql, values)
        guard let first = rows.first?.first else { return nil }
        if case .text(let text) = first { return text }
        return nil
    }

    func transaction<T>(_ body: () throws -> T) throws -> T {
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func prepare(_ sql: String, _ values: [SQLValue]) throws -> Statement {
        guard let handle else { throw StoreError("The database is closed") }
        var raw: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &raw, nil) == SQLITE_OK, let raw else {
            let text = String(cString: sqlite3_errmsg(handle))
            throw StoreError(text)
        }
        let statement = Statement(raw: raw, handle: handle)
        try statement.bind(values)
        return statement
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

private final class Statement {
    private let raw: OpaquePointer
    private let handle: OpaquePointer

    init(raw: OpaquePointer, handle: OpaquePointer) {
        self.raw = raw
        self.handle = handle
    }

    deinit {
        sqlite3_finalize(raw)
    }

    func bind(_ values: [SQLValue]) throws {
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            let code: Int32
            switch value {
            case .null:
                code = sqlite3_bind_null(raw, position)
            case .int(let number):
                code = sqlite3_bind_int64(raw, position, number)
            case .text(let text):
                code = sqlite3_bind_text(raw, position, text, -1, sqliteTransient)
            }
            guard code == SQLITE_OK else {
                throw StoreError(String(cString: sqlite3_errmsg(handle)))
            }
        }
    }

    /// Returns true when a row is available, false when the statement is done.
    func step() throws -> Bool {
        let code = sqlite3_step(raw)
        if code == SQLITE_ROW { return true }
        if code == SQLITE_DONE { return false }
        throw StoreError(String(cString: sqlite3_errmsg(handle)))
    }

    func row() throws -> [SQLValue] {
        let count = Int(sqlite3_column_count(raw))
        return (0..<count).map { index in
            let column = Int32(index)
            switch sqlite3_column_type(raw, column) {
            case SQLITE_NULL:
                return .null
            case SQLITE_INTEGER:
                return .int(sqlite3_column_int64(raw, column))
            case SQLITE_TEXT:
                guard let pointer = sqlite3_column_text(raw, column) else { return .null }
                let length = Int(sqlite3_column_bytes(raw, column))
                let buffer = UnsafeBufferPointer(start: pointer, count: length)
                return .text(String(decoding: buffer, as: UTF8.self))
            default:
                if let text = sqlite3_column_text(raw, column) {
                    return .text(String(cString: text))
                }
                return .null
            }
        }
    }
}
