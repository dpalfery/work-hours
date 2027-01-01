import Foundation
import HoursApp
import HoursCore
import HoursStore
import Testing

@MainActor
final class SourcesAppTests {
    private let calendar = utcCalendar()

    private func write(_ relative: String, in home: URL, text: String, modified: Date) throws {
        let url = home.appending(path: relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
    }

    @Test func testNoSourcesRunsOnlyBuiltInReaders() {
        let names = DefaultReaders.specs(sources: SourcesConfig()).map(\.name)
        #expect(names == ["git", "Mac usage", "Browser history", "Claude", "Codex",
                               "OpenCode", "Antigravity", "Copilot"])
        let withSources = DefaultReaders.specs(sources: SourcesConfig(
            transcripts: [TranscriptSource(name: "Calls", path: "~/Notes/{project}/*.md")],
            timelines: [TimelineSource(name: "Journal", path: "~/Notes/{date}.md", heading: "Timeline")],
            documents: [DocumentSource(name: "Documents", path: "~/Documents")]
        )).map(\.name)
        #expect(withSources == ["git", "Calls", "Journal", "Documents", "Mac usage",
                                     "Browser history", "Claude", "Codex", "OpenCode",
                                     "Antigravity", "Copilot"])
    }

    @Test func testNoSourcesReadsNoNotesOrDocumentsAndOffDisablesBuiltIns() async throws {
        let now = utcDate(2026, 12, 22, 23, 0, calendar: calendar)
        let rig = try await TestRig(now: now)
        defer { rig.cleanup() }
        try write("Notes/LARK/calls/one.md", in: rig.home, text: """
        ---
        date: 2026-12-22
        title: Should not be read
        granola_id: gran-nope
        ---
        **Alice Example** (09:00): Secret words.
        """, modified: now)
        try write("Documents/note.md", in: rig.home, text: "secret document", modified: now)
        _ = await rig.model.runNow()
        let interval = DateInterval(start: utcDate(2026, 12, 22, 0, 0, calendar: calendar),
                                    end: utcDate(2026, 12, 23, 0, 0, calendar: calendar))
        let evidence = try await rig.store.evidence(in: interval)
        #expect(!(evidence.contains { [.call, .callTail, .journalMeeting, .journalNote,
                                            .plannedMeeting, .fileEdit, .fileShared].contains($0.kind) }))

        let offSpecs = DefaultReaders.specs(sources: SourcesConfig(off: ["Claude"]))
        let claude = try #require(offSpecs.first { $0.name == "Claude" })
        #expect(claude.reader is DisabledReader)
        let offResult = try claude.reader.read(interval, context: ReaderContext(home: rig.home, machine: "TestMac"))
        #expect(offResult.evidence.isEmpty)
        #expect(offResult.note == "Off")
    }

    @Test func testWorkdayFromStoreDrivesModelCalculation() async throws {
        let now = utcDate(2026, 12, 22, 23, 0, calendar: calendar) // Tuesday
        let focus = Evidence(id: "f", kind: .appFocus, start: utcDate(2026, 12, 22, 19, 0, calendar: calendar),
                             end: utcDate(2026, 12, 22, 19, 30, calendar: calendar),
                             project: nil, machine: "TestMac", app: "com.example.App")
        let reader = FakeReader(name: "Mac usage") { _, _ in
            ReaderResult(evidence: [focus], note: "1 focus")
        }
        let rig = try await TestRig(readers: [ReaderSpec(reader: reader, kinds: [.appFocus])], now: now)
        defer { rig.cleanup() }
        _ = await rig.model.runNow()
        let before = try #require(rig.model.result(for: DayKey("2026-12-22")))
        #expect(before.allocations.filter { $0.status == .ignored }.map(\.decidedBy) == ["Outside working hours"])

        try await rig.store.saveWorkday(Workday(days: Weekday.workdays, from: "08:00", to: "20:00"))
        await rig.model.refresh()
        let after = try #require(rig.model.result(for: DayKey("2026-12-22")))
        #expect(after.allocations.filter { $0.status == .ignored }.isEmpty)
        #expect(!(after.allocations.filter { $0.status == .review }.isEmpty))
    }

    @Test func testOffRemovesEvidenceFromUnconfirmedDaysAndKeepsConfirmedDay() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let rig = try await TestRig(now: now)
        defer { rig.cleanup() }
        for (day, title) in [("2026-12-22", "Today call"), ("2026-12-21", "Yesterday call")] {
            try write("Notes/LARK/calls/\(day).md", in: rig.home, text: """
            ---
            date: \(day)
            title: \(title)
            granola_id: gran-\(day)
            ---
            **Alice Example** (09:00): Hello there.
            **Bob Example** (09:05): Hi.
            """, modified: now)
        }
        let source = TranscriptSource(name: "Calls", path: "~/Notes/{project}/calls/*.md")
        try await rig.model.saveSources(SourcesConfig(transcripts: [source]))
        await rig.model.waitForFollowUp()

        let yesterday = DayKey("2026-12-21")
        let today = DayKey("2026-12-22")
        await rig.model.refresh()
        let todayResult = try #require(rig.model.result(for: today))
        #expect(abs((todayResult.totals["LARK"] ?? 0) - (10 * 60)) <= 1)
        try await rig.model.confirm(day: yesterday)
        let confirmedBeforeValue = try await rig.store.confirmed(yesterday)
        let confirmedBefore = try #require(confirmedBeforeValue)
        #expect(abs((confirmedBefore.totals["LARK"] ?? 0) - (10 * 60)) <= 1)

        try await rig.model.saveSources(SourcesConfig(off: ["Calls"], transcripts: [source]))
        await rig.model.waitForFollowUp()
        await rig.model.refresh()
        let interval = try #require(today.interval(calendar: calendar))
        let evidence = try await rig.store.evidence(in: interval)
        #expect(!(evidence.contains { $0.kind == .call }))
        let confirmedAfterValue = try await rig.store.confirmed(yesterday)
        let confirmedAfter = try #require(confirmedAfterValue)
        #expect(confirmedAfter.totals == confirmedBefore.totals)
        let todayAfter = try #require(rig.model.result(for: today))
        #expect(todayAfter.allocations.filter { $0.kindEvidenceCall }.isEmpty)
    }

    @Test func testImportSourcesReplacesOnlyPresentPartsAndExportRoundTrips() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let rig = try await TestRig(now: now)
        defer { rig.cleanup() }
        let documents = DocumentSource(name: "Docs", path: "~/Documents")
        try await rig.model.saveSources(SourcesConfig(
            off: ["Copilot"], codeFolders: ["~/code"],
            workday: Workday(days: Weekday.workdays, from: "08:00", to: "18:00"),
            documents: [documents]
        ))
        let calls = TranscriptSource(name: "Calls", path: "~/Notes/{project}/*.md")
        let imported = SourcesConfig(
            workday: Workday(days: [.mon, .tue], from: "09:00", to: "17:00"),
            transcripts: [calls]
        )
        try await rig.model.importSetup(SetupFile(version: 1, sources: imported))
        await rig.model.waitForFollowUp()
        let storedSources = rig.model.sources
        #expect(storedSources.offList == ["Copilot"])
        #expect(storedSources.codeFolderList == ["~/code"])
        #expect(storedSources.documentList.map(\.name) == ["Docs"])
        #expect(storedSources.transcriptList.map(\.name) == ["Calls"])
        let workday = try await rig.store.workday()
        #expect(workday == Workday(days: [.mon, .tue], from: "09:00", to: "17:00"))

        let exported = try await rig.model.exportSetup()
        #expect(exported.sources?.workday == workday)
        #expect(exported.sources?.documentList == [documents])
        #expect(exported.sources?.transcriptList == [calls])
        #expect(try SetupFile.decode(exported.encode()).sources?.codeFolderList == ["~/code"])

        // A partial file that turns off a reader defined by an earlier file is valid.
        try await rig.model.importSetup(SetupFile(version: 1, sources: SourcesConfig(off: ["Calls"])))
        await rig.model.waitForFollowUp()
        let afterOff = rig.model.sources
        #expect(afterOff.offList == ["Calls"])
        #expect(afterOff.transcriptList.map(\.name) == ["Calls"])
        #expect(afterOff.documentList.map(\.name) == ["Docs"])
    }

    @Test func testRemovingTheLastSourceRemovesItsTimeFromThisMacOnly() async throws {
        let now = utcDate(2026, 12, 22, 23, 0, calendar: calendar)
        let rig = try await TestRig(now: now)
        defer { rig.cleanup() }
        try write("Notes/LARK/calls/one.md", in: rig.home, text: """
        ---
        date: 2026-12-22
        title: Weekly call
        ---
        **Alice Example** (09:00): Hello.
        **Alice Example** (09:04): Bye.
        """, modified: now)
        let other = Evidence(id: "other-call", kind: .call, start: utcDate(2026, 12, 22, 14, 0, calendar: calendar),
                             end: utcDate(2026, 12, 22, 14, 30, calendar: calendar), project: "LARK", machine: "OtherMac")
        let day = DateInterval(start: utcDate(2026, 12, 22, 0, 0, calendar: calendar),
                               end: utcDate(2026, 12, 23, 0, 0, calendar: calendar))
        try await rig.store.replaceEvidence([other], kinds: [.call], in: day)

        try await rig.model.saveSources(SourcesConfig(transcripts: [
            TranscriptSource(name: "Calls", path: "~/Notes/{project}/calls/*.md"),
        ]))
        await rig.model.waitForFollowUp()
        _ = await rig.model.runNow()
        var calls = try await rig.store.evidence(in: day).filter { $0.kind == .call }
        #expect(calls.count == 2)

        try await rig.model.saveSources(SourcesConfig(transcripts: []))
        await rig.model.waitForFollowUp()
        _ = await rig.model.runNow()
        calls = try await rig.store.evidence(in: day).filter { $0.kind == .call }
        #expect(calls.map(\.machine) == ["OtherMac"])
    }

    @Test func testSourceNamesCannotClashAndOldOffNamesAreDropped() {
        let clash = SourcesConfig(transcripts: [TranscriptSource(name: "git", path: "~/Notes/*.md")])
        #expect(SourcesValidation.problems(in: clash) == ["git is the name of a built-in source. Choose another name."])
        #expect(SourcesConfig(off: ["Copilot", "Gone"]).withoutUnknownOff.offList == ["Copilot"])
    }

    @Test func testAChosenFolderBecomesAPatternThatMatchesItsNotes() throws {
        let rig = FileManager.default.temporaryDirectory.appendingPathComponent("Chosen-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: rig) }
        try write("Notes/2026-12-22.md", in: rig, text: "x", modified: Date())
        for path in [SourcesSettingsLogic.transcriptPath(inFolder: "~/Notes"),
                     SourcesSettingsLogic.timelinePath(inFolder: "~/Notes")] {
            #expect(PathPattern.problem(in: path) == nil)
            #expect(PathPattern(path).matchFiles(in: rig).count == 1)
        }
    }

    @Test func testSourcesSettingsLogicAndFolderPaths() throws {
        var sources = SourcesConfig()
        sources = SourcesSettingsLogic.setBuiltIn("Copilot", on: false, in: sources)
        #expect(sources.offList == ["Copilot"])
        #expect(!(SourcesSettingsLogic.isBuiltInOn("Copilot", in: sources)))
        sources = SourcesSettingsLogic.setBuiltIn("Copilot", on: true, in: sources)
        #expect(sources.offList.isEmpty)
        #expect(SourcesSettingsLogic.newTranscript().path == "~/Notes/{project}/calls/*.md")
        #expect(SourcesSettingsLogic.newTimeline().heading == "Timeline of the Day")
        #expect(SourcesSettingsLogic.newDocument().path == "~/Documents")

        let tempHome = FileManager.default.temporaryDirectory
            .appendingPathComponent("SourcesLogic-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempHome) }
        let folder = tempHome.appending(path: "Notes/LARK/calls")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "one.md")
        try "x".write(to: file, atomically: true, encoding: .utf8)
        #expect(SourcesSettingsLogic.displayPath(for: folder, home: tempHome) == "~/Notes/LARK/calls")
        #expect(SourcesSettingsLogic.pathMatches("~/Notes/{project}/calls/*.md", url: file, home: tempHome))
        #expect(!(SourcesSettingsLogic.pathMatches("~/Other/{project}/*.md", url: file, home: tempHome)))
        #expect(SourcesSettingsLogic.timeText(minutes: 9 * 60) == "09:00")
        #expect(SettingsTab.sources.title == "Sources")
    }

    @Test func testTestSourcesReportsCountsProjectsAndSkippedWithoutNoteText() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let rig = try await TestRig(now: now)
        defer { rig.cleanup() }
        let secretTitle = "Bluebird secret title"
        let secretBody = "Very private words nobody else should see"
        try write("Notes/LARK/calls/one.md", in: rig.home, text: """
        ---
        date: 2026-12-22
        title: \(secretTitle)
        granola_id: gran-s1
        ---
        **Alice Example** (09:00): \(secretBody)
        """, modified: now)
        try write("Notes/LARK/calls/bad.md", in: rig.home, text: "no front matter here\n", modified: now)
        let source = TranscriptSource(name: "Calls", path: "~/Notes/{project}/calls/*.md")
        let candidate = SourcesConfig(transcripts: [source])
        let pendingBefore = try await rig.store.pendingRecords(limit: 500)
        let report = await rig.model.testSources(candidate, days: 7)
        let pendingAfter = try await rig.store.pendingRecords(limit: 500)
        #expect(pendingBefore == pendingAfter, "Test saves nothing")

        let row = try #require(report.rows.first { $0.name == "Calls" })
        #expect(row.filesMatched == 2)
        #expect(row.timedEntries == 1)
        #expect(row.projects == ["LARK"])
        #expect(!(row.skipped.isEmpty))
        let dump = String(describing: report)
        #expect(!(dump.contains(secretTitle)))
        #expect(!(dump.contains(secretBody)))
        #expect(!(dump.contains("Alice")))
        #expect(!(dump.contains("Example")))
    }
}

private extension Allocation {
    var kindEvidenceCall: Bool { reason == "Call" }
}
