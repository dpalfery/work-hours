import Foundation

/// Everything a reader needs. Readers must use `home` and never the real home folder directly,
/// so tests can point them at fixtures.
public struct ReaderContext: Sendable {
    public var home: URL
    public var machine: String
    public var matcher: ProjectMatcher
    /// Plain names or email parts that identify the user in git and Office metadata. Matching ignores case.
    /// An empty list matches nobody.
    public var me: [String]
    public var timeZone: TimeZone
    /// The `sources` part of the setup file, per this Mac.
    public var sources: SourcesConfig

    public init(home: URL, machine: String, matcher: ProjectMatcher = .init(),
                me: [String] = [], timeZone: TimeZone = .current,
                sources: SourcesConfig = SourcesConfig()) {
        self.home = home
        self.machine = machine
        self.matcher = matcher
        self.me = me
        self.timeZone = timeZone
        self.sources = sources
    }

    public var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = timeZone
        return c
    }

    /// Every OneDrive folder on this Mac.
    public var oneDrives: [URL] {
        let root = home.appending(path: "Library/CloudStorage")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { $0.hasPrefix("OneDrive") }
            .sorted().map { root.appending(path: $0) }
    }

    public func isMe(_ text: String) -> Bool {
        let lower = text.lowercased()
        return me.contains { part in
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !trimmed.isEmpty && lower.contains(trimmed)
        }
    }
}

public struct SourceRunStats: Sendable, Equatable {
    public var filesMatched: Int
    public var timedEntries: Int
    /// Short reasons files were left out. Never file contents or titles.
    public var skipped: [String]

    public init(filesMatched: Int = 0, timedEntries: Int = 0, skipped: [String] = []) {
        self.filesMatched = filesMatched
        self.timedEntries = timedEntries
        self.skipped = skipped
    }
}

public struct ReaderResult: Sendable {
    public var evidence: [Evidence]
    /// One line for the status screen, such as "54 repos, 1370 events".
    public var note: String
    /// Parts that could not be read. A reader should return what it could read and list the rest here.
    public var warnings: [String]
    /// Counts for the Sources test screen, when the reader can give them.
    public var stats: SourceRunStats?

    public init(evidence: [Evidence], note: String, warnings: [String] = [], stats: SourceRunStats? = nil) {
        self.evidence = evidence
        self.note = note
        self.warnings = warnings
        self.stats = stats
    }
}

public enum ReaderError: Error, Sendable, Equatable {
    /// The source is protected and the app lacks Full Disk Access.
    case needsFullDiskAccess(String)
    /// The source is not on this Mac. Not a failure.
    case notInstalled(String)
}

/// Reads one source. Strictly read-only: copy live databases before opening them.
public protocol EvidenceReader: Sendable {
    var name: String { get }
    func read(_ interval: DateInterval, context: ReaderContext) throws -> ReaderResult
}
