import FilesReader
import Foundation
import GitReader
import HoursCore
import HoursStore
import MacUsageReader
import NotesReaders
import SessionReaders

/// One reader with the evidence kinds it alone owns.
public struct ReaderSpec: Sendable {
    public let reader: any EvidenceReader
    public let kinds: Set<Evidence.Kind>

    public var name: String { reader.name }

    public init(reader: any EvidenceReader, kinds: Set<Evidence.Kind>) {
        self.reader = reader
        self.kinds = kinds
    }
}

/// A reader turned off by name. It reads nothing and its kinds are cleared from unconfirmed days.
public struct DisabledReader: EvidenceReader {
    public let name: String

    public init(name: String) {
        self.name = name
    }

    public func read(_ interval: DateInterval, context: ReaderContext) throws -> ReaderResult {
        ReaderResult(evidence: [], note: "Off", stats: SourceRunStats())
    }
}

/// The readers the app runs, with the kinds each one owns.
public enum DefaultReaders {
    /// Kinds no reader in `specs` owns, because the last source for them was removed.
    public static func unownedKinds(in specs: [ReaderSpec]) -> Set<Evidence.Kind> {
        specs.reduce(into: Set(Evidence.Kind.allCases)) { $0.subtract($1.kinds) }
    }

    public static func specs(sources: SourcesConfig = SourcesConfig()) -> [ReaderSpec] {
        let off = Set(sources.offList)
        var specs: [ReaderSpec] = []

        func add(_ name: String, kinds: Set<Evidence.Kind>, make: () -> any EvidenceReader) {
            let reader = off.contains(name) ? DisabledReader(name: name) : make()
            specs.append(ReaderSpec(reader: reader, kinds: kinds))
        }

        add("git", kinds: [.commit, .gitAction]) { GitReader() }
        for source in sources.transcriptList {
            add(source.name, kinds: [.call, .callTail]) { TranscriptReader(source: source) }
        }
        for source in sources.timelineList {
            let kinds: Set<Evidence.Kind> = source.counts == .planned
                ? [.plannedMeeting] : [.journalMeeting, .journalNote]
            add(source.name, kinds: kinds) { TimelineReader(source: source) }
        }
        for source in sources.documentList {
            add(source.name, kinds: [.fileEdit, .fileShared]) { DocumentReader(source: source) }
        }
        add("Mac usage", kinds: [.appFocus]) { AppUsageReader() }
        add("Browser history", kinds: [.webVisit]) { BrowserReader() }
        add("Claude", kinds: [.prompt, .agentActivity]) { ClaudeReader() }
        add("Codex", kinds: [.prompt, .agentActivity]) { CodexReader() }
        add("OpenCode", kinds: [.prompt, .agentActivity]) { OpenCodeReader() }
        add("Antigravity", kinds: [.prompt, .agentActivity]) { AntigravityReader() }
        add("Copilot", kinds: [.prompt, .agentActivity]) { CopilotReader() }
        return specs
    }
}

public struct ReaderOutcome: Sendable, Equatable {
    public var name: String
    public var note: String
    public var warnings: [String]
    public var error: String?
    public var needsFullDiskAccess: Bool
    public var notInstalled: Bool
    public var duration: TimeInterval
    public var succeeded: Bool
}

public struct CollectionReport: Sendable {
    public var outcomes: [ReaderOutcome]
    public var storeError: String?
    public var ranAt: Date
}

/// Runs readers off the main thread and stores their evidence in groups that share kinds.
public actor Collector {
    private var running = false

    public init() {}

    public var isRunning: Bool { running }

    /// Reads `interval` with every reader and stores the result. Returns nil when a run is
    /// already in progress. Readers sharing a kind are stored as one group; if any of them
    /// fails, the others' findings are added with `keepingMissing: true`.
    public func run(specs: [ReaderSpec], interval: DateInterval, context: ReaderContext,
                    store: HoursStore, now: Date) async -> CollectionReport? {
        guard !running else { return nil }
        running = true
        defer { running = false }

        var outcomes = [ReaderOutcome?](repeating: nil, count: specs.count)
        var storeError: String?

        for group in Self.grouped(specs) {
            var evidence: [Evidence] = []
            var anySucceeded = false
            var anyFailed = false

            for item in group.items {
                let spec = item.spec
                let began = Date()
                do {
                    let result = try spec.reader.read(interval, context: context)
                    outcomes[item.index] = ReaderOutcome(
                        name: spec.name, note: result.note, warnings: result.warnings, error: nil,
                        needsFullDiskAccess: false, notInstalled: false,
                        duration: Date().timeIntervalSince(began), succeeded: true
                    )
                    evidence.append(contentsOf: result.evidence)
                    anySucceeded = true
                } catch let error as ReaderError {
                    switch error {
                    case .notInstalled:
                        outcomes[item.index] = ReaderOutcome(
                            name: spec.name, note: "Not installed", warnings: [], error: nil,
                            needsFullDiskAccess: false, notInstalled: true,
                            duration: Date().timeIntervalSince(began), succeeded: false
                        )
                    case .needsFullDiskAccess:
                        outcomes[item.index] = ReaderOutcome(
                            name: spec.name, note: "", warnings: [], error: "Needs Full Disk Access",
                            needsFullDiskAccess: true, notInstalled: false,
                            duration: Date().timeIntervalSince(began), succeeded: false
                        )
                        anyFailed = true
                    }
                } catch {
                    outcomes[item.index] = ReaderOutcome(
                        name: spec.name, note: "", warnings: [], error: Self.message(for: error),
                        needsFullDiskAccess: false, notInstalled: false,
                        duration: Date().timeIntervalSince(began), succeeded: false
                    )
                    anyFailed = true
                }
            }

            if anyFailed {
                if anySucceeded {
                    do {
                        try await store.replaceEvidence(evidence, kinds: group.kinds, in: interval,
                                                        keepingMissing: true)
                    } catch {
                        if storeError == nil { storeError = Self.message(for: error) }
                    }
                }
            } else {
                do {
                    try await store.replaceEvidence(evidence, kinds: group.kinds, in: interval,
                                                    keepingMissing: false)
                } catch {
                    if storeError == nil { storeError = Self.message(for: error) }
                }
            }
        }

        return CollectionReport(outcomes: outcomes.compactMap { $0 }, storeError: storeError, ranAt: now)
    }

    private struct Group {
        var items: [(index: Int, spec: ReaderSpec)]
        var kinds: Set<Evidence.Kind>
    }

    /// Joins readers whose kind sets overlap, transitively.
    private static func grouped(_ specs: [ReaderSpec]) -> [Group] {
        var groups: [Group] = []
        for (index, spec) in specs.enumerated() {
            var merged = Group(items: [(index, spec)], kinds: spec.kinds)
            var i = 0
            while i < groups.count {
                if !groups[i].kinds.isDisjoint(with: merged.kinds) {
                    merged.items.append(contentsOf: groups[i].items)
                    merged.kinds.formUnion(groups[i].kinds)
                    groups.remove(at: i)
                } else {
                    i += 1
                }
            }
            groups.append(merged)
        }
        return groups
    }

    private static func message(for error: Error) -> String {
        if let readerError = error as? ReaderError {
            switch readerError {
            case .notInstalled: return "Not installed"
            case .needsFullDiskAccess: return "Needs Full Disk Access"
            }
        }
        let text = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        return String(text.prefix(200))
    }
}
