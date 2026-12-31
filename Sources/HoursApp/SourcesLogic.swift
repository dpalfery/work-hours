import Foundation
import HoursCore

public struct SourcesTestRow: Sendable, Equatable, Identifiable {
    public let name: String
    public let note: String
    public let filesMatched: Int
    public let timedEntries: Int
    public let projects: [String]
    public let skipped: [String]
    public let error: String?

    public var id: String { name }

    public init(name: String, note: String, filesMatched: Int, timedEntries: Int,
                projects: [String], skipped: [String], error: String?) {
        self.name = name
        self.note = note
        self.filesMatched = filesMatched
        self.timedEntries = timedEntries
        self.projects = projects
        self.skipped = skipped
        self.error = error
    }
}

public struct SourcesTestReport: Sendable, Equatable {
    public let rows: [SourcesTestRow]
    public let days: Int

    public init(rows: [SourcesTestRow], days: Int) {
        self.rows = rows
        self.days = days
    }
}

public struct BuiltInSourceInfo: Sendable, Equatable, Identifiable {
    public let name: String
    public let summary: String

    public var id: String { name }

    public init(name: String, summary: String) {
        self.name = name
        self.summary = summary
    }
}

/// Pure logic for the Sources screen and setup step.
public enum SourcesSettingsLogic {
    public static let builtInSources: [BuiltInSourceInfo] = [
        BuiltInSourceInfo(name: "git", summary: "Commits and git actions in repositories under your home folder."),
        BuiltInSourceInfo(name: "Mac usage", summary: "Apps in front and when your Mac was in use."),
        BuiltInSourceInfo(name: "Browser history", summary: "Page visits whose address or title names a project."),
        BuiltInSourceInfo(name: "Claude", summary: "Prompts and agent activity from Claude Code sessions."),
        BuiltInSourceInfo(name: "Codex", summary: "Prompts and agent activity from Codex sessions."),
        BuiltInSourceInfo(name: "OpenCode", summary: "Prompts and agent activity from OpenCode sessions."),
        BuiltInSourceInfo(name: "Antigravity", summary: "Prompts and agent activity from Antigravity sessions."),
        BuiltInSourceInfo(name: "Copilot", summary: "Prompts and agent activity from Copilot sessions."),
    ]

    public static func isBuiltInOn(_ name: String, in sources: SourcesConfig) -> Bool {
        !sources.offList.contains(name)
    }

    public static func setBuiltIn(_ name: String, on: Bool, in sources: SourcesConfig) -> SourcesConfig {
        var updated = sources
        var off = sources.offList
        if on {
            off.removeAll { $0 == name }
        } else if !off.contains(name) {
            off.append(name)
        }
        updated.off = off
        return updated
    }

    public static func newTranscript() -> TranscriptSource {
        TranscriptSource(name: "Calls", path: "~/Notes/{project}/calls/*.md")
    }

    public static func newTimeline() -> TimelineSource {
        TimelineSource(name: "Journal", path: "~/Notes/Journal/{date}.md", heading: "Timeline of the Day")
    }

    public static func newDocument() -> DocumentSource {
        DocumentSource(name: "Documents", path: "~/Documents")
    }

    /// A folder chosen in the panel as a `~/` path when it is under home.
    public static func displayPath(for url: URL, home: URL) -> String {
        let homePath = home.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        if path == homePath { return "~" }
        if path.hasPrefix(homePath + "/") { return "~/" + path.dropFirst(homePath.count + 1) }
        return path
    }

    /// A path that matches the notes inside a chosen folder.
    public static func transcriptPath(inFolder folder: String) -> String { folder + "/*.md" }
    public static func timelinePath(inFolder folder: String) -> String { folder + "/{date}.md" }

    /// True when the path pattern would match a file or folder at `url`.
    public static func pathMatches(_ patternText: String, url: URL, home: URL) -> Bool {
        let pattern = PathPattern(patternText)
        return pattern.matchFiles(in: home).contains { $0.url.standardizedFileURL.path == url.standardizedFileURL.path }
            || pattern.matchDirectories(in: home).contains {
                $0.url.standardizedFileURL.path == url.standardizedFileURL.path
            }
    }

    public static func timeText(minutes: Int) -> String {
        let value = ((minutes % 1440) + 1440) % 1440
        return String(format: "%02d:%02d", value / 60, value % 60)
    }
}
