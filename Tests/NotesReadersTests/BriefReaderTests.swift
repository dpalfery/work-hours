import Foundation
import Testing
import HoursCore
@testable import NotesReaders

final class BriefReaderTests: NotesTestBase {
    private let day = "2026-12-04"
    private let wholeDay = NotesTestSupport.interval("2026-12-04", from: 0, to: 1440)
    private let briefPath = "1-Personal/Morning-brief/Daily Brief — 2026-12-04.md"

    @Test func testReadsMeetingsSectionAndSkipsCancelled() throws {
        let text = """
        # Morning Brief
        ## Notes
        - 09:00–09:30 AM — Bluebird notes line
        ## Thursday Meetings
        - **9:00–9:30 AM — Bluebird sync**
        - 11:30 AM–1:30 PM — Harbor review
        - 14:00–15:00 — Bluebird planning (cancelled)
        - no time here — Harbor
        ## Later
        - 16:00–17:00 — Bluebird after section
        """
        try write(briefPath, text)
        let result = try NotesTestSupport.briefReader().read(wholeDay, context: context)
        let meetings = result.evidence.sorted { $0.start < $1.start }
        #expect(meetings.count == 2)
        #expect(meetings.map(\.kind) == [.plannedMeeting, .plannedMeeting])
        #expect(meetings.map(\.project) == ["Bluebird", "Harbor"])
        #expect(meetings[0].start == date(day, 9 * 60))
        #expect(meetings[0].end == date(day, 9 * 60 + 30))
        #expect(meetings[1].start == date(day, 11 * 60 + 30))
        #expect(meetings[1].end == date(day, 13 * 60 + 30))
        #expect(meetings[0].localDetail == "Bluebird sync")
        #expect(meetings[0].machine == "TestMac")
    }

    @Test func testAcceptsTildesAndAnyDash() throws {
        let text = """
        ## Meetings
        - **~8:00–8:50 AM — Bluebird sync**
        - 14:30 - 16:30 — Harbor planning
        - 10:00—11:00 AM — Bluebird review
        """
        try write(briefPath, text)
        let result = try NotesTestSupport.briefReader().read(wholeDay, context: context)
        let meetings = result.evidence.sorted { $0.start < $1.start }
        #expect(meetings.map(\.start) == [
            date(day, 8 * 60),
            date(day, 10 * 60),
            date(day, 14 * 60 + 30),
        ])
        #expect(meetings.map(\.end) == [
            date(day, 8 * 60 + 50),
            date(day, 11 * 60),
            date(day, 16 * 60 + 30),
        ])
        #expect(meetings.map(\.project) == ["Bluebird", "Bluebird", "Harbor"])
    }

    @Test func testDatalessBriefIsSkippedWithWarning() throws {
        try write(briefPath, "## Meetings\n- 9:00–9:30 AM — Bluebird sync\n")
        let result = try TimelineReader(source: NotesTestSupport.briefSource, datalessCheck: { _ in true }).read(wholeDay, context: context)
        #expect(result.evidence.isEmpty)
        #expect(!(result.warnings.isEmpty))
        #expect(result.warnings.allSatisfy { !$0.contains("Bluebird") })
    }

    @Test func testIntervalFilterAndMachineIndependentIDs() throws {
        try write(briefPath, "## Meetings\n- 9:00–9:30 AM — Bluebird sync\n")
        let reader = NotesTestSupport.briefReader()
        let inside = try reader.read(NotesTestSupport.interval(day, from: 9 * 60 + 10, to: 10 * 60), context: context)
        #expect(inside.evidence.count == 1)
        let before = try reader.read(NotesTestSupport.interval(day, from: 7 * 60, to: 9 * 60), context: context)
        #expect(before.evidence.isEmpty)
        let other = try reader.read(wholeDay, context: NotesTestSupport.context(home: home, machine: "OtherMac"))
        #expect(inside.evidence.first?.id == other.evidence.first?.id)
    }

    @Test func testNotInstalledWhenVaultMissing() {
        assertNotInstalled(NotesTestSupport.briefReader())
    }
}
