import Foundation
import HoursCore
import SyncClient

public enum SyncSettingsLogic {
    public static func normalizedServer(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func serverProblem(_ raw: String) -> String? {
        let text = normalizedServer(raw)
        if text.isEmpty { return "Enter the sync server address" }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              let host = url.host, !host.isEmpty else {
            return "The sync server address is not valid"
        }
        if scheme == "https" { return nil }
        if scheme == "http", isLoopback(host) { return nil }
        return "Use an https address, or http on this Mac"
    }

    private static func isLoopback(_ host: String) -> Bool {
        let lower = host.lowercased()
        if lower == "localhost" || lower == "::1" || lower == "[::1]" { return true }
        let parts = lower.split(separator: ".")
        guard parts.count == 4, parts.first == "127" else { return false }
        return parts.allSatisfy { Int($0).map { (0...255).contains($0) } ?? false }
    }

    /// Saves a token through `TokenStore`; an empty token deletes the stored one.
    @discardableResult
    public static func saveToken(_ raw: String, to store: any TokenStore) throws -> Bool {
        let token = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if token.isEmpty {
            try store.delete()
            return false
        }
        try store.save(token)
        return true
    }

    public static func hasStoredToken(in store: any TokenStore) -> Bool {
        let value = (try? store.read()) ?? nil
        return !(value ?? "").isEmpty
    }

    public static func tokenStatusText(stored: Bool) -> String {
        stored ? "A token is stored and is never shown again." : "No token is stored."
    }

    public static func lastSyncText(_ date: Date?) -> String {
        guard let date else { return "Never" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    public static func statusText(_ status: SyncStatus) -> String {
        status.message
    }
}

public enum RunTimeText {
    public static func text(minutes: Int) -> String {
        let value = ((minutes % 1440) + 1440) % 1440
        return String(format: "%02d:%02d", value / 60, value % 60)
    }

    public static func date(minutes: Int, calendar: Calendar, reference: Date) -> Date? {
        let value = ((minutes % 1440) + 1440) % 1440
        return calendar.date(bySettingHour: value / 60, minute: value % 60, second: 0, of: reference)
    }

    public static func minutes(from date: Date, calendar: Calendar) -> Int {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
    }
}

public struct SourceRow: Sendable, Equatable, Identifiable {
    public let name: String
    public let state: String
    public let lastSuccess: Date?
    public let warnings: [String]
    public let isProblem: Bool

    public var id: String { name }

    public init(name: String, state: String, lastSuccess: Date?, warnings: [String], isProblem: Bool) {
        self.name = name
        self.state = state
        self.lastSuccess = lastSuccess
        self.warnings = warnings
        self.isProblem = isProblem
    }
}

public enum SourceRows {
    public static func rows(from statuses: [ReaderStatus]) -> [SourceRow] {
        statuses.map { status in
            var state: String
            var problem = false
            if let error = status.error {
                state = error
                problem = true
            } else if status.note == "Not installed" {
                state = "Not installed"
            } else if status.note.isEmpty {
                state = status.lastSuccess == nil ? "No result yet" : "OK"
            } else {
                state = status.note
            }
            if status.needsAccess { problem = true }
            return SourceRow(name: status.name, state: state, lastSuccess: status.lastSuccess,
                             warnings: status.warnings, isProblem: problem)
        }
    }
}
