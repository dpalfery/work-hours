import Foundation
import Testing
import HoursCore
@testable import MacUsageReader

@Suite(.serialized)
final class AppUsageReaderTests: MacUsageTestCase {
    @Test func testBiomeAppFocusFiltersLockScreenJoinsShortGapsAndUsesBundleID() throws {
        let fixture = try makeFixture()
        try fixture.writeBiomeSpells([
            ("com.example.Editor", at(9), at(9.0 + 10.0 / 60)),
            ("com.example.Chat", at(9.0 + 10.0 / 60), at(9.0 + 10.5 / 60)),
            ("com.example.Editor", at(9.0 + 10.5 / 60), at(9.2)),          // 30 s after the first Editor spell
            ("com.example.Editor", at(9.0 + 21.0 / 60), at(9.4)),          // 60 s after the joined spell: a new stretch
            ("com.apple.loginwindow", at(9.5), at(9.6)),
            ("com.apple.ScreenSaver.Engine", at(9.6), at(9.7)),
        ])
        try fixture.writeKnowledge(lit: [(start: at(8), end: at(10))])
        let context = testContext(home: fixture.home)
        let result = try AppUsageReader().read(DateInterval(start: at(8), end: at(10)), context: context)

        #expect(result.warnings == [])
        #expect(result.evidence.allSatisfy { $0.kind == .appFocus })
        #expect(result.evidence.allSatisfy { $0.project == nil })
        #expect(result.evidence.allSatisfy { $0.machine == "test-mac" })
        #expect(!(result.evidence.contains { $0.app == "com.apple.loginwindow" || $0.app == "com.apple.ScreenSaver.Engine" }))

        let editor = result.evidence.filter { $0.app == "com.example.Editor" }.sorted { $0.start < $1.start }
        #expect(editor.count == 2)
        #expect(editor[0].start == at(9))
        #expect(abs(editor[0].end.timeIntervalSince(at(9.2)) - 0) <= 0.001)
        #expect(abs(editor[1].start.timeIntervalSince(at(9.0 + 21.0 / 60)) - 0) <= 0.001)
        #expect(abs(editor[1].end.timeIntervalSince(at(9.4)) - 0) <= 0.001)

        let chat = try #require(result.evidence.first { $0.app == "com.example.Chat" })
        #expect(abs(chat.start.timeIntervalSince(at(9.0 + 10.0 / 60)) - 0) <= 0.001)
        #expect(abs(chat.end.timeIntervalSince(at(9.0 + 10.5 / 60)) - 0) <= 0.001)
        #expect(result.note.contains("Biome"))
        #expect(!(result.note.contains("Editor")), "notes never carry app names or titles")
    }

    @Test func testIDsIncludeTheMachine() throws {
        let fixture = try makeFixture()
        try fixture.writeBiomeSpells([("com.example.Editor", at(9), at(10))])
        let interval = DateInterval(start: at(8), end: at(11))
        let one = try AppUsageReader().read(interval, context: testContext(home: fixture.home, machine: "mac-one"))
        let two = try AppUsageReader().read(interval, context: testContext(home: fixture.home, machine: "mac-two"))
        let oneEditor = one.evidence.filter { $0.app == "com.example.Editor" }
        let twoEditor = two.evidence.filter { $0.app == "com.example.Editor" }
        #expect(oneEditor.count == 1)
        #expect(twoEditor.count == 1)
        #expect(oneEditor[0].id != twoEditor[0].id)
    }

    @Test func testFallsBackToKnowledgeCForDaysBiomeHasNothing() throws {
        let fixture = try makeFixture()
        try fixture.writeBiomeSpells([("com.example.Editor", at(9, day: 0), at(10, day: 0))])
        try fixture.writeKnowledge(
            usage: [
                ("com.example.Chat", at(9, day: 1), at(10, day: 1)),
                ("com.apple.loginwindow", at(10, day: 1), at(11, day: 1)),
            ],
            synced: [("com.example.OtherMac", at(8, day: 1), at(12, day: 1))]
        )
        let context = testContext(home: fixture.home)
        let interval = DateInterval(start: at(0, day: 0), end: at(0, day: 3))
        let result = try AppUsageReader().read(interval, context: context)
        let focus = result.evidence.filter { $0.app != Evidence.usageRecorded }
        let byApp = Dictionary(grouping: focus, by: { $0.app ?? "" })
        #expect(Set(byApp.keys) == ["com.example.Editor", "com.example.Chat"])
        #expect(byApp["com.example.Chat"]?.count == 1)
        #expect(byApp["com.example.Chat"]?.first?.start == at(9, day: 1))
        #expect(byApp["com.example.Chat"]?.first?.end == at(10, day: 1))
        #expect(!(result.evidence.contains { $0.app == "com.example.OtherMac" }))
        #expect(result.note.contains("knowledgeC"), "the note says when a day used the fallback: \(result.note)")
    }

    @Test func testBiomeMissingDataForWholeIntervalUsesKnowledgeC() throws {
        let fixture = try makeFixture()
        try fixture.writeKnowledge(usage: [("com.example.Editor", at(9), at(10))])
        let result = try AppUsageReader().read(DateInterval(start: at(0), end: at(0, day: 1)),
                                                  context: testContext(home: fixture.home))
        let focus = result.evidence.filter { $0.app != Evidence.usageRecorded }
        #expect(focus.count == 1)
        #expect(focus.first?.app == "com.example.Editor")
        #expect(result.note.contains("knowledgeC"))
    }

    @Test func testRefusedBiomeThrowsNeedsFullDiskAccess() throws {
        let fixture = try makeFixture()
        try fixture.writeBiomeSpells([("com.example.Editor", at(9), at(10))])
        let stream = fixture.home.appendingPathComponent("Library/Biome/streams/restricted")
        try fixture.setPermissions(0o000, at: stream)
        defer { try? fixture.setPermissions(0o755, at: stream) }
                let thrownError = #expect(throws: (any Error).self) { try AppUsageReader().read(DateInterval(start: at(0), end: at(0, day: 1)),
                                                       context: testContext(home: fixture.home)) }
        if let error = thrownError {
            guard case ReaderError.needsFullDiskAccess = error else {
                Issue.record("expected needsFullDiskAccess, got \(error)"); return
            }
        
        } else {
            Issue.record("expected an error to be thrown")
        }
    }

    @Test func testMissingStoresReturnEmptyWithDisplayWarning() throws {
        let fixture = try makeFixture()
        let result = try AppUsageReader().read(DateInterval(start: at(0), end: at(0, day: 1)),
                                               context: testContext(home: fixture.home))
        #expect(result.evidence.isEmpty)
        #expect(result.warnings.contains { $0.localizedCaseInsensitiveContains("display") })
    }

    @Test func testBadChecksumAndTruncatedFileDoNotLoseGoodRecords() throws {
        let fixture = try makeFixture()
        try fixture.writeBiomeSpells([("com.example.Editor", at(9), at(10))], created: at(0))

        // A second file with a bad-checksum event and a good event.
        let badPayload = fixture.screenTimeEntry("com.example.Bad", at: at(11), starting: true)
        let goodStartPayload = fixture.screenTimeEntry("com.example.Good", at: at(12), starting: true)
        let goodEndPayload = fixture.screenTimeEntry("com.example.Good", at: at(12.5), starting: false)
        let badFileURL = try fixture.writeBiome(entries: [
            (.written, at(11).timeIntervalSinceReferenceDate, badPayload),
            (.written, at(12).timeIntervalSinceReferenceDate, goodStartPayload),
            (.written, at(12.5).timeIntervalSinceReferenceDate, goodEndPayload),
        ], created: at(0.5))
        var badBytes = try Data(contentsOf: badFileURL)
        // First entry's payload begins after the 32-byte header and 8-byte prefix.
        badBytes[40] ^= 0xFF
        try badBytes.write(to: badFileURL)

        // A third, truncated file.
        let truncated = try fixture.writeBiomeSpells([("com.example.Truncated", at(13), at(14))], created: at(1))
        let short = try Data(contentsOf: truncated).prefix(40)
        try Data(short).write(to: truncated)

        let result = try AppUsageReader().read(DateInterval(start: at(0), end: at(24)), context: testContext(home: fixture.home))
        let apps = Set(result.evidence.compactMap(\.app))
        #expect(apps.contains("com.example.Editor"))
        #expect(apps.contains("com.example.Good"))
        #expect(!(apps.contains("com.example.Bad")))
        #expect(!(apps.contains("com.example.Truncated")))
    }

    @Test func testRefusedKnowledgeFallbackThrowsNeedsFullDiskAccess() throws {
        let fixture = try makeFixture()
        try fixture.writeKnowledge(usage: [("com.example.Editor", at(9), at(10))])
        let db = fixture.home.appendingPathComponent("Library/Application Support/Knowledge/knowledgeC.db")
        try fixture.setPermissions(0o000, at: db)
        defer { try? fixture.setPermissions(0o644, at: db) }
                let thrownError = #expect(throws: (any Error).self) { try AppUsageReader().read(DateInterval(start: at(0), end: at(0, day: 1)),
                                                       context: testContext(home: fixture.home)) }
        if let error = thrownError {
            guard case ReaderError.needsFullDiskAccess = error else {
                Issue.record("expected needsFullDiskAccess, got \(error)"); return
            }
        
        } else {
            Issue.record("expected an error to be thrown")
        }
    }

    @Test func testDarkStretchesCutAppFocusWhileUnknownBeforeAndAfterStay() throws {
        let fixture = try makeFixture()
        try fixture.writeBiomeSpells([
            ("com.example.Editor", at(8), at(9)),      // before the first lit session: unknown
            ("com.example.Editor", at(10), at(11)),    // lit
            ("com.example.Editor", at(11.5), at(11.75)), // between lit sessions: dark, no switches
            ("com.example.Editor", at(13), at(14)),    // after the last lit session: unknown
        ])
        try fixture.writeKnowledge(lit: [
            (start: at(10), end: at(11)),
            (start: at(12), end: at(13)),
        ])
        let result = try AppUsageReader().read(DateInterval(start: at(8), end: at(15)),
                                                context: testContext(home: fixture.home))
        let focus = result.evidence.filter { $0.app == "com.example.Editor" }.sorted { $0.start < $1.start }
        #expect(focus.count == 3)
        #expect(focus[0].start == at(8))
        #expect(focus[0].end == at(9))
        #expect(focus[1].start == at(10))
        #expect(focus[1].end == at(11))
        #expect(focus[2].start == at(13))
        #expect(focus[2].end == at(14))
        #expect(result.warnings.isEmpty)
    }

    /// The app reads a few days at a time, so a dark day may hold no display record itself.
    @Test func testDayThatWasDarkThroughoutIsCutWhenReadOnItsOwn() throws {
        let fixture = try makeFixture()
        try fixture.writeBiomeSpells([("com.example.Agent", at(9, day: 1), at(15, day: 1))])
        try fixture.writeKnowledge(lit: [
            (start: at(8), end: at(10)),
            (start: at(8, day: 2), end: at(10, day: 2)),
        ])
        let result = try AppUsageReader().read(DateInterval(start: at(0, day: 1), end: at(0, day: 2)),
                                                context: testContext(home: fixture.home))
        #expect(!(result.evidence.contains { $0.app == "com.example.Agent" }))
        #expect(result.warnings == [])
    }

    @Test func testTwoSwitchesInsideDarkAreNotEnough() throws {
        let fixture = try makeFixture()
        try fixture.writeBiomeSpells([
            ("com.example.A", at(9), at(9.5)),
            ("com.example.B", at(9.5), at(9.6)),
            ("com.example.C", at(9.6), at(16)),
        ])
        try fixture.writeKnowledge(lit: [
            (start: at(8), end: at(9)),
            (start: at(17), end: at(18)),
        ])
        let result = try AppUsageReader().read(DateInterval(start: at(8), end: at(18)),
                                                context: testContext(home: fixture.home))
        let apps = result.evidence.filter { $0.app?.hasPrefix("com.example.") == true }
        #expect(apps.isEmpty, "two switches in a dark stretch do not keep focus")
    }

    @Test func testThreeSwitchesWithinTenMinutesKeepFocusFromFirstToLastSwitch() throws {
        let fixture = try makeFixture()
        try fixture.writeBiomeSpells([
            ("com.example.A", at(9), at(9.5)),
            ("com.example.B", at(9.5), at(9.6)),
            ("com.example.C", at(9.6), at(9.65)),
            ("com.example.D", at(9.65), at(16)),
        ])
        try fixture.writeKnowledge(lit: [
            (start: at(8), end: at(9)),
            (start: at(17), end: at(18)),
        ])
        let result = try AppUsageReader().read(DateInterval(start: at(8), end: at(18)),
                                                context: testContext(home: fixture.home))
        let kept = result.evidence.filter { $0.app?.hasPrefix("com.example.") == true }.sorted { $0.start < $1.start }
        #expect(kept.count == 2)
        #expect(kept[0].app == "com.example.B")
        #expect(kept[0].start == at(9.5))
        #expect(kept[0].end == at(9.6))
        #expect(kept[1].app == "com.example.C")
        #expect(kept[1].start == at(9.6))
        #expect(kept[1].end == at(9.65))
    }

    @Test func testThreeSwitchesCountUpToTenMinutesApartAndNoFurther() throws {
        func keptMinutes(_ switches: [Double]) throws -> [Double] {
            let fixture = try makeFixture()
            var spells = [("com.example.App0", at(9), at(10 + switches[0] / 60))]
            for (index, minute) in switches.enumerated() {
                let end = index + 1 < switches.count ? 10 + switches[index + 1] / 60 : 16
                spells.append(("com.example.App\(index + 1)", at(10 + minute / 60), at(end)))
            }
            try fixture.writeBiomeSpells(spells)
            try fixture.writeKnowledge(lit: [(start: at(8), end: at(9)), (start: at(17), end: at(18))])
            let result = try AppUsageReader().read(DateInterval(start: at(8), end: at(18)),
                                                    context: testContext(home: fixture.home))
            let kept = result.evidence.filter { $0.app?.hasPrefix("com.example.") == true }
            guard let first = kept.map(\.start).min(), let last = kept.map(\.end).max() else { return [] }
            return [first, last].map { ($0.timeIntervalSince(at(10)) / 60).rounded() }
        }
        #expect(try keptMinutes([0, 5, 11]) == [])
        #expect(try keptMinutes([0, 5, 10]) == [0, 10])
        #expect(try keptMinutes([0, 9, 11, 16]) == [9, 16])
    }

    @Test func testMissingDisplayRecordsKeepFocusAndWarn() throws {
        let fixture = try makeFixture()
        try fixture.writeBiomeSpells([("com.example.Editor", at(9), at(10))])
        let result = try AppUsageReader().read(DateInterval(start: at(8), end: at(11)),
                                                context: testContext(home: fixture.home))
        let editor = result.evidence.filter { $0.app == "com.example.Editor" }
        #expect(editor.count == 1)
        #expect(editor[0].start == at(9))
        #expect(editor[0].end == at(10))
        #expect(result.warnings.contains { $0.localizedCaseInsensitiveContains("display") })
    }

    @Test func testUnreadableDisplayRecordsKeepFocusAndWarn() throws {
        let fixture = try makeFixture()
        try fixture.writeBiomeSpells([("com.example.Editor", at(9), at(10))])
        let db = fixture.home.appendingPathComponent("Library/Application Support/Knowledge/knowledgeC.db")
        try FileManager.default.createDirectory(at: db.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a sqlite database".utf8).write(to: db)
        let result = try AppUsageReader().read(DateInterval(start: at(8), end: at(11)),
                                                context: testContext(home: fixture.home))
        let editor = result.evidence.filter { $0.app == "com.example.Editor" }
        #expect(editor.count == 1)
        #expect(editor[0].start == at(9))
        #expect(editor[0].end == at(10))
        #expect(result.warnings.contains { $0.localizedCaseInsensitiveContains("display") })
    }

    @Test func testUsageRecordedMarkersCoverDaysBetweenFirstAndLastRecord() throws {
        let fixture = try makeFixture()
        try fixture.writeBiomeSpells([
            ("com.example.Editor", at(10, day: 1), at(11, day: 1)),
            ("com.example.Editor", at(10, day: 3), at(11, day: 3)),
        ])
        let interval = DateInterval(start: at(0, day: 0), end: at(12, day: 3))
        let result = try AppUsageReader().read(interval, context: testContext(home: fixture.home))
        #expect(result.note.contains("2 app periods"))

        let markers = result.evidence.filter { $0.app == Evidence.usageRecorded }
        #expect(markers.count == 3)
        #expect(markers.allSatisfy { $0.kind == .appFocus && $0.project == nil && $0.machine == "test-mac" })
        let byDay = Dictionary(uniqueKeysWithValues: markers.map { (DayKey($0.start, calendar: utcCalendar).description, $0) })
        let day1 = try #require(byDay["2026-10-02"])
        let day2 = try #require(byDay["2026-10-03"])
        let day3 = try #require(byDay["2026-10-04"])
        #expect(day1.start == at(0, day: 1))
        #expect(day1.end == at(0, day: 2))
        #expect(day2.start == at(0, day: 2))
        #expect(day2.end == at(0, day: 3))
        #expect(day3.start == at(0, day: 3))
        #expect(day3.end == at(12, day: 3))
        #expect(day1.id == Evidence.id(.appFocus, "test-mac", Evidence.usageRecorded, "2026-10-02"))
        #expect(!(byDay["2026-10-01"] != nil), "the day before the first record is not covered")
    }

    @Test func testUsageRecordedMarkerCoversADayWithoutRecordsBetweenStoreRange() throws {
        let fixture = try makeFixture()
        try fixture.writeBiomeSpells([
            ("com.example.Editor", at(10, day: 1), at(11, day: 1)),
            ("com.example.Editor", at(10, day: 3), at(11, day: 3)),
        ])
        let result = try AppUsageReader().read(DateInterval(start: at(0, day: 2), end: at(0, day: 3)),
                                                context: testContext(home: fixture.home))
        let markers = result.evidence.filter { $0.app == Evidence.usageRecorded }
        #expect(markers.count == 1)
        #expect(markers.first?.start == at(0, day: 2))
        #expect(markers.first?.end == at(0, day: 3))
        #expect(!(result.evidence.contains { $0.app == "com.example.Editor" }))
    }

    @Test func testOpenAppStopsAtIntervalEndOrNewestRecordAndKeepsItsIDAsItGrows() throws {
        let fixture = try makeFixture()
        let start = at(9)
        let newest = at(9.0 + 20.0 / 60)
        let ghostEnd = fixture.screenTimeEntry("com.example.Ghost", at: newest, starting: false)
        try fixture.writeBiome(entries: [
            (.written, start.timeIntervalSinceReferenceDate, fixture.screenTimeEntry("com.example.Editor", at: start, starting: true)),
            (.written, newest.timeIntervalSinceReferenceDate, ghostEnd),
        ])
        try fixture.writeKnowledge(lit: [(start: at(8), end: at(10))])
        let context = testContext(home: fixture.home)
        let first = try AppUsageReader().read(DateInterval(start: at(8), end: at(9.25)), context: context)
        let second = try AppUsageReader().read(DateInterval(start: at(8), end: at(9.0 + 40.0 / 60)), context: context)
        let firstEditor = try #require(first.evidence.first { $0.app == "com.example.Editor" })
        let secondEditor = try #require(second.evidence.first { $0.app == "com.example.Editor" })
        #expect(firstEditor.start == start)
        #expect(firstEditor.end == at(9.25))
        #expect(secondEditor.start == start)
        #expect(secondEditor.end == newest)
        #expect(firstEditor.id == secondEditor.id)
    }

    @Test func testAppPeriodSplitsAtLocalMidnight() throws {
        let fixture = try makeFixture()
        try fixture.writeBiomeSpells([("com.example.Editor", at(23), at(1, day: 1))])
        try fixture.writeKnowledge(lit: [(start: at(0), end: at(0, day: 2))])
        let result = try AppUsageReader().read(DateInterval(start: at(0), end: at(0, day: 2)),
                                                context: testContext(home: fixture.home))
        let pieces = result.evidence.filter { $0.app == "com.example.Editor" }.sorted { $0.start < $1.start }
        #expect(pieces.count == 2)
        #expect(pieces[0].start == at(23))
        #expect(pieces[0].end == at(0, day: 1))
        #expect(pieces[1].start == at(0, day: 1))
        #expect(pieces[1].end == at(1, day: 1))
        #expect(pieces[0].id == Evidence.id(.appFocus, "test-mac", "com.example.Editor", evidenceTimeKey(at(23))))
        #expect(pieces[1].id == Evidence.id(.appFocus, "test-mac", "com.example.Editor", evidenceTimeKey(at(0, day: 1))))
    }
}
