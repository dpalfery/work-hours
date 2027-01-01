import Foundation
import Testing
import HoursCore
@testable import NotesReaders

final class JournalReaderTests: NotesTestBase {
    private let day = "2026-12-03"
    private let wholeDay = NotesTestSupport.interval("2026-12-03", from: 0, to: 1440)

    private func journal(_ timeline: String) -> String {
        "# Other\n- **09:00–09:30 — Bluebird outside section**\n# Timeline of the Day\n\(timeline)\n# Later\n- **14:00–15:00 — Harbor after section**\n"
    }

    @Test func testParsesSectionFieldsProjectsAndKinds() throws {
        let text = journal("""
        - **~10:00–10:30 AM — Bluebird Daily Stand Up**
            **Project:** Harbor
            **Topic:** invented topic
            **Source:** invented source
        - **8:00–8:50 AM — Weekly Sync**
            **Project:** Harbor
        - **11:30 AM–1:30 PM — Focus time**
            **Topic:** Harbor
        """)
        try write("1-Personal/Journal/2026-12-03-journal.md", text)
        let result = try NotesTestSupport.journalReader().read(wholeDay, context: context)
        let entries = result.evidence.sorted { $0.start < $1.start }
        #expect(entries.count == 3)

        #expect(entries[0].kind == .journalMeeting)
        #expect(entries[0].project == "Harbor")
        #expect(entries[0].start == date(day, 8 * 60))
        #expect(entries[0].end == date(day, 8 * 60 + 50))
        #expect(entries[0].localDetail == "Weekly Sync")

        #expect(entries[1].kind == .journalMeeting)
        #expect(entries[1].project == "Bluebird")
        #expect(entries[1].start == date(day, 10 * 60))
        #expect(entries[1].end == date(day, 10 * 60 + 30))

        #expect(entries[2].kind == .journalNote)
        #expect(entries[2].project == "Harbor")
        #expect(entries[2].start == date(day, 11 * 60 + 30))
        #expect(entries[2].end == date(day, 13 * 60 + 30))
    }

    @Test func testRangesAcrossNoonAndMidnight() throws {
        let cases: [(String, Int, Int)] = [
            ("12:30–1:00", 750, 780), ("11:30–1:00", 690, 780), ("11:30 AM–1:00", 690, 780), ("11–1 PM", 660, 780),
            ("23:00–00:30", 1380, 1470), ("11:00 PM–1:00 AM", 1380, 1500), ("11 PM–1:00", 1380, 1500),
            ("11:30–12:30 AM", 1410, 1470),
        ]
        for (text, start, end) in cases {
            let range = NotesSupport.timeRangeMatch(in: text)?.range
            #expect(range?.start == start)
            #expect(range?.end == end)
        }
        for text in ["9:00–8:30", "13:00–1:00", "10:00–10:00", "5:00 PM–9:00 AM"] {
            #expect(NotesSupport.timeRangeMatch(in: text) == nil)
        }
    }

    @Test func testARepeatedLineCountsOnce() throws {
        let line = "- **9:00–9:30 AM — Bluebird sync**\n"
        try write("1-Personal/Journal/2026-12-03-journal.md", journal(line + line))
        #expect(try NotesTestSupport.journalReader().read(wholeDay, context: context).evidence.count == 1)
    }

    @Test func testAcceptsTimeFormatsDashesTildeAndFourHourLimit() throws {
        let text = journal("""
        - **14:30–16:30 — Bluebird deep work**
        - **~9:00 - 9:30 AM — Harbor chat**
        - **9:00–13:00 — Bluebird four hours**
        - **9:00–13:01 — Harbor too long**
        - **No time here — Bluebird**
        - **11:30 AM–1:30 PM — Harbor review**
        - **10:00—11:00 AM — Bluebird sync**
        """)
        try write("1-Personal/Journal/2026-12-03-journal.md", text)
        let result = try NotesTestSupport.journalReader().read(wholeDay, context: context)
        let entries = result.evidence.sorted { $0.start < $1.start }
        #expect(entries.map(\.start) == [
            date(day, 9 * 60),
            date(day, 9 * 60),
            date(day, 10 * 60),
            date(day, 11 * 60 + 30),
            date(day, 14 * 60 + 30),
        ])
        #expect(entries.map(\.end) == [
            date(day, 9 * 60 + 30),
            date(day, 13 * 60),
            date(day, 11 * 60),
            date(day, 13 * 60 + 30),
            date(day, 16 * 60 + 30),
        ])
        #expect(entries.map(\.kind) == [.journalNote, .journalNote, .journalMeeting, .journalMeeting, .journalNote])
        #expect(entries.map(\.project) == ["Harbor", "Bluebird", "Bluebird", "Harbor", "Bluebird"])
    }

    @Test func testClassifiesMeetingsVersusNotes() throws {
        let titles = ["Deep work", "Team chat", "Email triage", "Client review", "Design discussion", "Random admin"]
        let lines = titles.enumerated().map { i, title in
            "- **\(String(format: "%02d:00–%02d:10", 8 + i, 8 + i)) — \(title)**"
        }.joined(separator: "\n")
        try write("1-Personal/Journal/2026-12-03-journal.md", journal(lines))
        let result = try NotesTestSupport.journalReader().read(wholeDay, context: context)
        let entries = result.evidence.sorted { $0.start < $1.start }
        #expect(entries.map(\.localDetail) == titles)
        #expect(entries.map(\.kind) == [.journalNote, .journalNote, .journalNote, .journalMeeting, .journalMeeting, .journalNote])
    }

    @Test func testDatalessFileSkippedWithWarningAndOtherFileKept() throws {
        try write("1-Personal/Journal/2026-12-03-journal.md", journal("- **10:00–10:30 AM — Bluebird sync**"))
        try write("1-Personal/Journal/2026-12-04-journal.md", "# Timeline of the Day\n- **10:00–10:30 AM — Harbor sync**")
        let reader = TimelineReader(source: NotesTestSupport.journalSource, datalessCheck: { $0.lastPathComponent.hasPrefix("2026-12-03") })
        let result = try reader.read(NotesTestSupport.interval("2026-12-03", from: 0, to: 2880), context: context)
        #expect(result.evidence.count == 1)
        #expect(result.evidence[0].project == "Harbor")
        #expect(!(result.warnings.isEmpty))
        #expect(result.warnings.allSatisfy { !$0.contains("Bluebird") && !$0.contains("Harbor") })
    }

    @Test func testIntervalFilterAndMachineIndependentIDs() throws {
        try write("1-Personal/Journal/2026-12-03-journal.md", journal("- **10:00–10:30 AM — Bluebird sync**"))
        let reader = NotesTestSupport.journalReader()
        let inside = try reader.read(NotesTestSupport.interval(day, from: 10 * 60 + 10, to: 11 * 60), context: context)
        #expect(inside.evidence.count == 1)
        let before = try reader.read(NotesTestSupport.interval(day, from: 8 * 60, to: 10 * 60), context: context)
        #expect(before.evidence.isEmpty)
        let other = try reader.read(wholeDay, context: NotesTestSupport.context(home: home, machine: "OtherMac"))
        #expect(inside.evidence.first?.id == other.evidence.first?.id)
    }

    @Test func testNotInstalledWhenVaultMissing() {
        assertNotInstalled(NotesTestSupport.journalReader())
    }
}
