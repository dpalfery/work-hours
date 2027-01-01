import Foundation
import Testing
import HoursCore
@testable import NotesReaders

final class CallReaderTests: NotesTestBase {
    private let day = "2026-12-03"
    private let wholeDay = NotesTestSupport.interval("2026-12-03", from: 0, to: 1440)

    private func transcript(day: String? = "2026-12-03", title: String = "Bluebird planning call",
                            granolaID: String? = "gran-abc-123", body: [String]) -> String {
        var lines = ["---"]
        if let day { lines.append("date: \(day)") }
        lines.append("title: \(title)")
        if let granolaID { lines.append("granola_id: \(granolaID)") }
        lines.append("---")
        lines.append(contentsOf: body)
        return lines.joined(separator: "\n")
    }

    @Test func testReadsTranscriptWithStretchAndProject() throws {
        let body = [
            "**Alice Example** (08:00): Hello there.",
            "**Bob Example** (08:02): Hi.",
            "**Alice Example** (08:05): Next topic.",
        ]
        try write("ClientOne/calls/transcripts/one.md", transcript(body: body))
        let result = try NotesTestSupport.transcriptReader().read(wholeDay, context: context)
        #expect(result.evidence.count == 1)
        let call = try #require(result.evidence.first)
        #expect(call.kind == .call)
        #expect(call.project == "MatchedClient")
        #expect(call.machine == "TestMac")
        #expect(call.start == date(day, 8 * 60))
        #expect(call.end == date(day, 8 * 60 + 6))
        #expect(call.localDetail == "Bluebird planning call")
        #expect(call.id == Evidence.id(.call, "gran-abc-123", String(Int(date(day, 8 * 60).timeIntervalSince1970))))
    }

    @Test func testClientFolderDecidesProject() throws {
        let body = ["**Alice Example** (09:00): Hello."]
        try write("1-Personal/calls/transcripts/private.md", transcript(granolaID: "g1", body: body))
        try write("ClientOne/calls/transcripts/client.md", transcript(granolaID: "g2", body: body))
        try write("PlainFolder/calls/transcripts/plain.md", transcript(granolaID: "g3", body: body))
        let result = try NotesTestSupport.transcriptReader().read(wholeDay, context: context)
        #expect(Set(result.evidence.compactMap(\.project)) == ["Private", "MatchedClient", "PlainFolder"])
    }

    @Test func testSplitsOnSixMinuteGapButNotFive() throws {
        let body = [
            "**A** (08:00): One.",
            "**B** (08:05): Two.",
            "**A** (08:11): Three.",
            "**B** (08:12): Four.",
        ]
        try write("ClientOne/calls/transcripts/gap.md", transcript(body: body))
        let result = try NotesTestSupport.transcriptReader().read(wholeDay, context: context)
        let calls = result.evidence.sorted { $0.start < $1.start }
        #expect(calls.count == 2)
        #expect(calls[0].start == date(day, 8 * 60))
        #expect(calls[0].end == date(day, 8 * 60 + 6))
        #expect(calls[1].start == date(day, 8 * 60 + 11))
        #expect(calls[1].end == date(day, 8 * 60 + 13))
        #expect(calls.map(\.kind) == [.call, .call])
    }

    @Test func testSplitsWhenClockGoesBackwards() throws {
        let body = [
            "**A** (10:10): One.",
            "**B** (10:15): Two.",
            "**A** (10:12): Three.",
        ]
        try write("ClientOne/calls/transcripts/back.md", transcript(body: body))
        let result = try NotesTestSupport.transcriptReader().read(wholeDay, context: context)
        let calls = result.evidence.sorted { $0.start < $1.start }
        #expect(calls.count == 2)
        #expect(calls[0].start == date(day, 10 * 60 + 10))
        #expect(calls[0].end == date(day, 10 * 60 + 16))
        #expect(calls[1].start == date(day, 10 * 60 + 12))
        #expect(calls[1].end == date(day, 10 * 60 + 13))
    }

    @Test func testGapOfTenMinutesStartsCallTailAndStaysTail() throws {
        let body = [
            "**A** (09:00): One.",
            "**B** (09:01): Two.",
            "**A** (09:12): After long gap.",
            "**B** (09:13): Still here.",
            "**A** (09:20): Later.",
        ]
        try write("ClientOne/calls/transcripts/tail.md", transcript(body: body))
        let result = try NotesTestSupport.transcriptReader().read(wholeDay, context: context)
        let calls = result.evidence.sorted { $0.start < $1.start }
        #expect(calls.map(\.kind) == [.call, .callTail, .callTail])
        #expect(calls.map(\.start) == [date(day, 9 * 60), date(day, 9 * 60 + 12), date(day, 9 * 60 + 20)])
        #expect(calls.map(\.end) == [date(day, 9 * 60 + 2), date(day, 9 * 60 + 14), date(day, 9 * 60 + 21)])
    }

    @Test func testCallPastMidnightUsesNextDay() throws {
        let body = [
            "**A** (23:58): One.",
            "**B** (23:59): Two.",
            "**A** (00:01): Three.",
            "**B** (00:03): Four.",
        ]
        try write("ClientOne/calls/transcripts/midnight.md", transcript(body: body))
        let result = try NotesTestSupport.transcriptReader().read(NotesTestSupport.interval("2026-12-03", from: 0, to: 2880), context: context)
        let calls = result.evidence.sorted { $0.start < $1.start }
        #expect(calls.count == 2)
        #expect(calls[0].start == date(day, 23 * 60 + 58))
        #expect(calls[0].end == date(day, 24 * 60))
        #expect(calls[1].start == date(day, 24 * 60 + 1))
        #expect(calls[1].end == date(day, 24 * 60 + 4))
        #expect(calls.map(\.kind) == [.call, .call])
    }

    @Test func testDuplicateTranscriptsKeepUnionOnce() throws {
        let first = transcript(granolaID: "gran-same", body: [
            "**A** (10:00): One.",
            "**B** (10:02): Two.",
        ])
        let second = transcript(granolaID: "gran-same", body: [
            "**A** (10:01): One again.",
            "**B** (10:05): Two again.",
        ])
        try write("ClientOne/calls/transcripts/b.md", first)
        try write("ClientOne/calls/transcripts/a.md", second)
        try write("ClientOne/calls/transcripts/other.md", transcript(granolaID: "gran-other", body: [
            "**A** (11:00): Separate call.",
        ]))
        let result = try NotesTestSupport.transcriptReader().read(wholeDay, context: context)
        let calls = result.evidence.sorted { $0.start < $1.start }
        #expect(calls.count == 2)
        #expect(calls[0].start == date(day, 10 * 60))
        #expect(calls[0].end == date(day, 10 * 60 + 6))
        #expect(calls[0].id == Evidence.id(.call, "gran-same", String(Int(date(day, 10 * 60).timeIntervalSince1970))))
        #expect(calls[1].start == date(day, 11 * 60))
    }

    @Test func testDatalessTranscriptIsSkippedWithWarning() throws {
        try write("ClientOne/calls/transcripts/dataless.md", transcript(body: [
            "**A** (08:00): Private words must not leak.",
        ]))
        let result = try TranscriptReader(source: NotesTestSupport.transcriptSource, datalessCheck: { _ in true }).read(wholeDay, context: context)
        #expect(result.evidence.isEmpty)
        #expect(!(result.warnings.isEmpty))
        #expect(result.warnings.allSatisfy { !$0.contains("Private words") && !$0.contains("Bluebird planning call") })
    }

    @Test func testBadLineOrBadTranscriptDoesNotLoseOthers() throws {
        try write("ClientOne/calls/transcripts/badline.md", transcript(body: [
            "**A** (08:00): One.",
            "**B** (28:99): Bad time.",
            "**A** (08:03): Three.",
        ]))
        try write("ClientOne/calls/transcripts/nodate.md", "---\ntitle: No date\ngranola_id: g9\n---\n**A** (10:00): Hi.\n")
        let result = try NotesTestSupport.transcriptReader().read(wholeDay, context: context)
        #expect(result.evidence.count == 1)
        #expect(result.evidence[0].start == date(day, 8 * 60))
        #expect(result.evidence[0].end == date(day, 8 * 60 + 4))
        #expect(!(result.warnings.isEmpty))
    }

    @Test func testIntervalEdgesAndMachineIndependentIDs() throws {
        try write("ClientOne/calls/transcripts/edges.md", transcript(granolaID: "g-edges", body: [
            "**A** (10:00): One.",
            "**B** (10:05): Two.",
            "**A** (10:09): Three.",
        ]))
        let reader = NotesTestSupport.transcriptReader()
        let inside = try reader.read(NotesTestSupport.interval(day, from: 10 * 60, to: 10 * 60 + 11), context: context)
        #expect(inside.evidence.count == 1)
        let touching = try reader.read(NotesTestSupport.interval(day, from: 10 * 60 + 10, to: 11 * 60), context: context)
        #expect(touching.evidence.isEmpty)
        let otherContext = NotesTestSupport.context(home: home, machine: "OtherMac")
        let other = try reader.read(wholeDay, context: otherContext)
        #expect(inside.evidence.first?.id == other.evidence.first?.id)
    }

    @Test func testNotInstalledWhenVaultMissing() {
        assertNotInstalled(NotesTestSupport.transcriptReader())
    }
}
