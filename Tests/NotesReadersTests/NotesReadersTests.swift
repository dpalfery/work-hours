import Foundation
import Testing
import HoursCore
@testable import NotesReaders

enum NotesTestSupport {
    static let timeZone = TimeZone(secondsFromGMT: 0)!
    static let matcher = ProjectMatcher([
        ProjectDefinition(name: "Bluebird", patterns: ["bluebird"]),
        ProjectDefinition(name: "Harbor", patterns: ["harbor"]),
        ProjectDefinition(name: "MatchedClient", patterns: ["notes/clientone/"]),
        ProjectDefinition(name: "Private", patterns: ["notes/1-personal/"]),
    ])

    static let vaultPattern = "~/Library/CloudStorage/OneDrive-Contoso/Notes"

    /// The old hard-coded layout written as configuration.
    static let transcriptSource = TranscriptSource(
        name: "Calls", path: "\(vaultPattern)/{project}/calls/transcripts/*.md",
        dateField: "date", titleField: "title", idField: "granola_id"
    )

    static let journalSource = TimelineSource(
        name: "Journals", path: "\(vaultPattern)/1-Personal/Journal/{date}-journal.md",
        heading: "Timeline of the Day", counts: .attended,
        projectFields: ["Project", "Topic", "Source"]
    )

    static let briefSource = TimelineSource(
        name: "Briefs", path: "\(vaultPattern)/1-Personal/Morning-brief/Daily Brief*{date}.md",
        heading: "*meetings", counts: .planned,
        projectFields: ["Prep"], skipWords: ["cancel"]
    )

    static let documentSource = DocumentSource(
        name: "Files", path: "~/Library/CloudStorage/OneDrive*",
        types: ["docx", "xlsx", "xlsm", "pptx", "md", "html", "pdf", "vsdx", "drawio"],
        skipFolders: ["node_modules", ".git", ".obsidian", ".smart-env", "tools", "recordings", "1-personal", "calls"],
        sharedFolders: ["Shortcuts"]
    )

    static let oldLayoutSources = SourcesConfig(
        off: [], codeFolders: ["~/git", "~/git/personal", "~/Code"],
        workday: Workday(days: Weekday.workdays, from: "08:00", to: "18:00"),
        transcripts: [transcriptSource], timelines: [journalSource, briefSource],
        documents: [documentSource]
    )

    static func transcriptReader() -> TranscriptReader { TranscriptReader(source: transcriptSource) }
    static func journalReader() -> TimelineReader { TimelineReader(source: journalSource) }
    static func briefReader() -> TimelineReader { TimelineReader(source: briefSource) }

    static func makeHome() throws -> URL {
        let home = FileManager.default.temporaryDirectory.appending(path: "work-hours-notes-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    static func addVault(in home: URL) throws -> URL {
        let vault = home.appending(path: "Library/CloudStorage/OneDrive-Contoso/Notes")
        try FileManager.default.createDirectory(at: vault.appending(path: "1-Personal"), withIntermediateDirectories: true)
        return vault
    }

    static func context(home: URL, machine: String = "TestMac", timeZone: TimeZone = timeZone,
                        matcher: ProjectMatcher = matcher,
                        sources: SourcesConfig = NotesTestSupport.oldLayoutSources) -> ReaderContext {
        ReaderContext(home: home, machine: machine, matcher: matcher, me: ["tester"], timeZone: timeZone,
                      sources: sources)
    }

    static func write(_ text: String, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    static func date(_ day: String, _ minutes: Int) -> Date {
        let p = day.split(separator: "-").compactMap { Int($0) }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let base = calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2]))!
        let dayOffset = minutes / 1440
        let minuteInDay = ((minutes % 1440) + 1440) % 1440
        let shifted = calendar.date(byAdding: .day, value: dayOffset, to: base)!
        let parts = calendar.dateComponents([.year, .month, .day], from: shifted)
        return calendar.date(from: DateComponents(year: parts.year, month: parts.month, day: parts.day,
                                                 hour: minuteInDay / 60, minute: minuteInDay % 60))!
    }

    static func interval(_ day: String, from: Int, to: Int) -> DateInterval {
        DateInterval(start: date(day, from), end: date(day, to))
    }
}

class NotesTestBase {
    var home: URL = URL(fileURLWithPath: "/nonexistent")
    var vault: URL = URL(fileURLWithPath: "/nonexistent")
    var context: ReaderContext!

    init() throws {
        home = try NotesTestSupport.makeHome()
        vault = try NotesTestSupport.addVault(in: home)
        context = NotesTestSupport.context(home: home)
    }

    deinit {
        try? FileManager.default.removeItem(at: home)
    }

    func write(_ relative: String, _ text: String) throws {
        try NotesTestSupport.write(text, to: vault.appending(path: relative))
    }

    func date(_ day: String, _ minutes: Int) -> Date {
        NotesTestSupport.date(day, minutes)
    }

    func assertNotInstalled(_ reader: some EvidenceReader) {
        let missingHome = URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString)")
        let ctx = NotesTestSupport.context(home: missingHome)
        let interval = DateInterval(start: date("2026-12-03", 0), end: date("2026-12-04", 0))
                let thrownError = #expect(throws: (any Error).self) { try reader.read(interval, context: ctx) }
        if let error = thrownError {
            guard case ReaderError.notInstalled = error else {
                Issue.record("expected notInstalled, got \(error)")
                return
            }
        
        } else {
            Issue.record("expected an error to be thrown")
        }
    }
}
