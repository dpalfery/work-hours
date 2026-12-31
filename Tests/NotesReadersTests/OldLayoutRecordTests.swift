import Foundation
import HoursCore
import XCTest
@testable import NotesReaders

/// Records what the old readers produced on the old layout, then checks that the same layout
/// written as configuration gives the same evidence with the same IDs.
final class OldLayoutRecordTests: XCTestCase {
    private var home: URL!
    private var vault: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("OldLayout-\(UUID().uuidString)", isDirectory: true)
        vault = home.appending(path: "Library/CloudStorage/OneDrive-Contoso/Notes")
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let home { try? FileManager.default.removeItem(at: home) }
    }

    private func write(_ relative: String, _ text: String) throws {
        let url = vault.appending(path: relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    private func makeFixture() throws {
        let call = { (client: String, file: String, id: String?, date: String, title: String, body: [String]) in
            var lines = ["---", "date: \(date)", "title: \(title)"]
            if let id { lines.append("granola_id: \(id)") }
            lines.append("---")
            lines.append(contentsOf: body)
            try self.write("\(client)/calls/transcripts/\(file)", lines.joined(separator: "\n"))
        }
        try call("ClientOne", "one.md", "gran-abc-123", "2026-12-03", "Bluebird planning call", [
            "**Alice Example** (08:00): Hello there.",
            "**Bob Example** (08:02): Hi.",
            "**Alice Example** (08:05): Next topic.",
        ])
        try call("ClientOne", "gap.md", "gran-gap", "2026-12-03", "Bluebird follow up", [
            "**Alice Example** (11:00): One.",
            "**Bob Example** (11:12): After a gap.",
            "**Alice Example** (11:13): Still here.",
        ])
        try call("1-Personal", "private.md", "gran-private", "2026-12-03", "Private note", [
            "**Alice Example** (09:00): Hello.",
        ])
        try call("PlainFolder", "plain.md", nil, "2026-12-03", "Plain call", [
            "**Alice Example** (10:00): Hi.",
        ])
        try write("1-Personal/Journal/2026-12-03-journal.md", """
        # Other
        - **09:00–09:30 — Bluebird outside section**
        # Timeline of the Day
        - **~10:00–10:30 AM — Bluebird Daily Stand Up**
            **Project:** Harbor
            **Topic:** invented topic
            **Source:** invented source
        - **8:00–8:50 AM — Weekly Sync**
            **Project:** Harbor
        - **11:30 AM–1:30 PM — Focus time**
            **Topic:** Harbor
        - **14:30–16:30 — Bluebird deep work**
        # Later
        - **14:00–15:00 — Harbor after section**
        """)
        try write("1-Personal/Morning-brief/Daily Brief — 2026-12-04.md", """
        # Morning Brief
        ## Notes
        - 09:00–09:30 AM — Bluebird notes line
        ## Thursday Meetings
        - **9:00–9:30 AM — Bluebird sync**
        - 11:30 AM–1:30 PM — Harbor review
        - 14:00–15:00 — Bluebird planning (cancelled)
        - no time here — Harbor
        - 15:00–15:30 — Weekly planning — Prep: Harbor
        ## Later
        - 16:00–17:00 — Bluebird after section
        """)
    }

    /// The old readers' result on this fixture, recorded before they moved to configuration.
    private let recordedCalls = """
    805daca6aa63488fbc7cb5035d8fb09c|call|1796284800|1796285160|MatchedClient|Bluebird planning call|TestMac
    40c3602652ae48f5be94fabae48ab19e|call|1796288400|1796288460|Private|Private note|TestMac
    ef48af067622edba8a6c9f2d4c6dcc10|call|1796292000|1796292060|PlainFolder|Plain call|TestMac
    c610fd637c066231d23ccf6a8af649fe|call|1796295600|1796295660|MatchedClient|Bluebird follow up|TestMac
    600fb8964914a1065779e3af664bee5e|callTail|1796296320|1796296440|MatchedClient|Bluebird follow up|TestMac
    """

    private let recordedJournals = """
    5dd4622b2965b9617fc4f7ece83ecf9e|journalMeeting|1796284800|1796287800|Harbor|Weekly Sync|TestMac
    f2cd6801b14b57fd26c7dd3629f3b62c|journalMeeting|1796292000|1796293800|Bluebird|Bluebird Daily Stand Up|TestMac
    9989401646d4acb67a9d05e8c26e6adc|journalNote|1796297400|1796304600|Harbor|Focus time|TestMac
    ed39308c4b8ff47b6bdc771c6babc904|journalNote|1796308200|1796315400|Bluebird|Bluebird deep work|TestMac
    """

    private let recordedBriefs = """
    29d2ff7259f2a7275fc9ab298c4936d8|plannedMeeting|1796374800|1796376600|Bluebird|Bluebird sync|TestMac
    e9cec5380f0de9289c683b9697cf81b4|plannedMeeting|1796383800|1796391000|Harbor|Harbor review|TestMac
    4cf24a6f35459c50e5f74114511ab1b2|plannedMeeting|1796396400|1796398200|Harbor|Weekly planning|TestMac
    """

    private func lines(_ result: ReaderResult) -> String {
        result.evidence.map { e in
            let start = Int(e.start.timeIntervalSince1970)
            let end = Int(e.end.timeIntervalSince1970)
            return "\(e.id)|\(e.kind.rawValue)|\(start)|\(end)|\(e.project ?? "-")|\(e.localDetail ?? "-")|\(e.machine)"
        }.joined(separator: "\n")
    }

    func testOldLayoutAsConfigurationGivesTheSameEvidenceAndIDs() throws {
        try makeFixture()
        let interval = DateInterval(start: Date(timeIntervalSince1970: 1_796_169_600),
                                    end: Date(timeIntervalSince1970: 1_796_428_800))
        let ctx = NotesTestSupport.context(home: home, matcher: NotesTestSupport.matcher,
                                           sources: NotesTestSupport.oldLayoutSources)
        XCTAssertEqual(lines(try NotesTestSupport.transcriptReader().read(interval, context: ctx)), recordedCalls)
        XCTAssertEqual(lines(try NotesTestSupport.journalReader().read(interval, context: ctx)), recordedJournals)
        XCTAssertEqual(lines(try NotesTestSupport.briefReader().read(interval, context: ctx)), recordedBriefs)
    }

    func testTwoTranscriptEntriesEachReportTheirOwnStatus() throws {
        try makeFixture()
        let other = home.appending(path: "Voice/SecondFolder")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try """
        ---
        date: 2026-12-03
        title: Second call
        granola_id: gran-second
        ---
        **Alice Example** (12:00): Second.
        """.write(to: other.appending(path: "second.md"), atomically: true, encoding: .utf8)
        let interval = NotesTestSupport.interval("2026-12-03", from: 0, to: 1440)
        let second = TranscriptSource(
            name: "Second calls",
            path: "~/Voice/{project}/*.md"
        )
        let ctx = NotesTestSupport.context(home: home, matcher: NotesTestSupport.matcher,
                                           sources: NotesTestSupport.oldLayoutSources)
        let firstResult = try NotesTestSupport.transcriptReader().read(interval, context: ctx)
        let secondResult = try TranscriptReader(source: second).read(interval, context: ctx)
        XCTAssertEqual(firstResult.evidence.count, 5)
        XCTAssertEqual(secondResult.evidence.count, 1)
        XCTAssertEqual(secondResult.evidence.first?.project, "SecondFolder")
        XCTAssertNotEqual(firstResult.note, secondResult.note)
    }
}
