import Foundation

/// A JSON value with no schema, used for record bodies so newer fields survive.
public enum JSONValue: Codable, Sendable, Hashable {
    case null
    case bool(Bool)
    case int(Int64)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int64.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) {
            self = .array(value)
        } else if let value = try? container.decode([String: JSONValue].self) {
            self = .object(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported JSON value")
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value): try container.encode(value)
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }
}

/// One synced record. `(table, id)` is its key and `updatedAt` plus `machine` decide conflicts.
public struct SyncRecord: Codable, Sendable, Hashable {
    public static let tables: Set<String> = [
        "evidence", "projects", "codes", "rules", "corrections", "confirmations", "settings",
    ]

    public var table: String
    public var id: String
    public var updatedAt: Date
    public var machine: String
    public var deleted: Bool
    public var body: JSONValue?

    public init(table: String, id: String, updatedAt: Date, machine: String,
                deleted: Bool = false, body: JSONValue? = nil) {
        self.table = table
        self.id = id
        self.updatedAt = updatedAt
        self.machine = machine
        self.deleted = deleted
        self.body = body
    }

    private enum CodingKeys: String, CodingKey {
        case table, id, updatedAt, machine, deleted, body
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        table = try container.decode(String.self, forKey: .table)
        id = try container.decode(String.self, forKey: .id)
        let time = try container.decode(String.self, forKey: .updatedAt)
        guard let milliseconds = SyncTime.parse(time) else {
            throw DecodingError.dataCorruptedError(forKey: .updatedAt, in: container,
                                                   debugDescription: "Invalid updatedAt")
        }
        updatedAt = SyncTime.date(milliseconds)
        machine = try container.decode(String.self, forKey: .machine)
        deleted = try container.decode(Bool.self, forKey: .deleted)
        body = try container.decodeIfPresent(JSONValue.self, forKey: .body)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(table, forKey: .table)
        try container.encode(id, forKey: .id)
        try container.encode(SyncTime.string(SyncTime.milliseconds(updatedAt)), forKey: .updatedAt)
        try container.encode(machine, forKey: .machine)
        try container.encode(deleted, forKey: .deleted)
        if let body {
            try container.encode(body, forKey: .body)
        } else {
            try container.encodeNil(forKey: .body)
        }
    }
}

public struct SyncState: Codable, Sendable, Equatable {
    public var cursor: Int
    public var store: String?

    public init(cursor: Int = 0, store: String? = nil) {
        self.cursor = cursor
        self.store = store
    }
}

enum SyncTime {
    static func milliseconds(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    static func date(_ milliseconds: Int64) -> Date {
        Date(timeIntervalSince1970: Double(milliseconds) / 1000)
    }

    static func normalize(_ date: Date) -> Date {
        Self.date(milliseconds(date))
    }

    static func string(_ milliseconds: Int64) -> String {
        let date = Self.date(milliseconds)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let parts = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let fraction = ((milliseconds % 1000) + 1000) % 1000
        return String(format: "%04d-%02d-%02dT%02d:%02d:%02d.%03dZ",
                      parts.year ?? 0, parts.month ?? 0, parts.day ?? 0,
                      parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0, fraction)
    }

    /// Parses ISO 8601 UTC with up to nanosecond fractions, truncated to milliseconds.
    static func parse(_ text: String) -> Int64? {
        let bytes = Array(text.utf8)
        guard bytes.count >= 20, bytes[4] == 45, bytes[7] == 45, bytes[10] == 84,
              bytes[13] == 58, bytes[16] == 58 else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            var value = 0
            for index in range {
                let byte = bytes[index]
                guard byte >= 48, byte <= 57 else { return nil }
                value = value * 10 + Int(byte - 48)
            }
            return value
        }
        guard let year = number(0..<4), let month = number(5..<7), let day = number(8..<10),
              let hour = number(11..<13), let minute = number(14..<16), let second = number(17..<19) else {
            return nil
        }
        var index = 19
        var fractionMs = 0
        if index < bytes.count, bytes[index] == 46 {
            index += 1
            var digits: [Int] = []
            while index < bytes.count, bytes[index] >= 48, bytes[index] <= 57 {
                digits.append(Int(bytes[index] - 48))
                index += 1
            }
            guard !digits.isEmpty, digits.count <= 9 else { return nil }
            let padded = digits + Array(repeating: 0, count: max(0, 3 - digits.count))
            fractionMs = (padded[0] * 100) + (padded[1] * 10) + padded[2]
        }
        let suffix = String(decoding: bytes[index...], as: UTF8.self)
        guard suffix == "Z" || suffix == "+00:00" || suffix == "-00:00" else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        guard let date = calendar.date(from: DateComponents(year: year, month: month, day: day,
                                                           hour: hour, minute: minute, second: second)) else {
            return nil
        }
        return milliseconds(date) + Int64(fractionMs)
    }
}
