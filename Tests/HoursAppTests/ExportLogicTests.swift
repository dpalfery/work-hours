import Foundation
import HoursCore
import Testing
@testable import HoursApp

private func exportAllocation(_ start: Date, _ end: Date, code: String?,
                              status: Allocation.Status = .assigned) -> Allocation {
    Allocation(start: start, end: end, project: "ORCH", code: code, status: status,
               confidence: .high, decidedBy: "Rule", reason: "Call", evidenceIDs: [])
}

final class ExportLogicTests {
    @Test func testQuarterHourRoundingUsesLargestRemainder() {
        // 10 min and 20 min: 30 minutes in total, two quarter hours. 10 minutes has the larger remainder.
        let first = QuarterHourRounding.round(totals: ["A": 600, "B": 1200])
        #expect(first.map(\.quarterHours) == [1, 1])
        #expect(first.reduce(0) { $0 + $1.quarterHours } == 2)

        // 1 min and 29 min: 29 minutes takes both quarter hours; 1 minute rounds to zero.
        let second = QuarterHourRounding.round(totals: ["A": 60, "B": 1740])
        #expect(second.map(\.code) == ["A", "B"])
        #expect(second.map(\.quarterHours) == [0, 2])
        #expect(second.reduce(0) { $0 + $1.quarterHours } == 2)

        // Three equal remainders break ties by code order.
        let tied = QuarterHourRounding.round(totals: ["C": 300, "A": 300, "B": 300], codeOrder: ["B", "A", "C"])
        #expect(tied.map(\.code) == ["B", "A", "C"])
        #expect(tied.map(\.quarterHours) == [1, 0, 0])

        // Total matches the day total rounded to the nearest quarter hour.
        let mixed: [String: TimeInterval] = ["A": 900, "B": 1800, "C": 420, "D": 2700]
        let rounded = QuarterHourRounding.round(totals: mixed)
        let expectedTotal = Int((mixed.values.reduce(0, +) / 900).rounded())
        #expect(rounded.reduce(0) { $0 + $1.quarterHours } == expectedTotal)
        #expect(rounded.map(\.quarterHours) == [1, 2, 0, 3])
        #expect(rounded.reduce(0) { $0 + $1.seconds } == mixed.values.reduce(0, +))
    }

    @Test func testExportRowsIncludeOnlyAssignedTimeAndWarnWhenUnconfirmed() {
        let cal = utcCalendar()
        let day = DayKey("2026-12-22")
        let start = utcDate(2026, 12, 22, 9, 0, calendar: cal)
        let result = DayResult(day: day, allocations: [
            exportAllocation(start, start.addingTimeInterval(3600), code: "ORCH"),
            exportAllocation(start.addingTimeInterval(3600), start.addingTimeInterval(7200), code: nil,
                             status: .review),
            exportAllocation(start.addingTimeInterval(7200), start.addingTimeInterval(10800), code: "ELM",
                             status: .ignored),
        ])
        let table = ExportBuilder.build(results: [result], days: [day])
        #expect(table.rows.count == 1)
        #expect(table.rows.first?.day == day)
        #expect(table.rows.first?.code == "ORCH")
        #expect(table.rows.first?.quarterHours == 4)
        #expect(table.rows.first?.hoursText == "1.0")
        #expect(table.unconfirmedDays == [day])
        #expect(table.warning == "1 day is not confirmed.")

        let confirmed = DayResult(day: day, allocations: result.allocations,
                                  confirmedAt: utcDate(2026, 12, 22, 12, 0, calendar: cal))
        let clean = ExportBuilder.build(results: [confirmed], days: [day])
        #expect(clean.warning == nil)
        #expect(clean.csv == "Date,Code,Hours\n2026-12-22,ORCH,1.0")

        let otherDay = DayKey("2026-12-21")
        let twoDays = ExportBuilder.build(results: [result], days: [otherDay, day])
        #expect(twoDays.unconfirmedDays == [day], "an empty day needs no confirming")
    }

    @Test func testCSVTextQuotesAndEscapesFormulas() {
        #expect(CSVText.csvField("ORCH") == "ORCH")
        #expect(CSVText.csvField("=SUM(A1)") == "'=SUM(A1)")
        #expect(CSVText.csvField("+1") == "'+1")
        #expect(CSVText.csvField("-1") == "'-1")
        #expect(CSVText.csvField("@cmd") == "'@cmd")
        #expect(CSVText.csvField("A,B") == "\"A,B\"")
        #expect(CSVText.csvField("A\"B") == "\"A\"\"B\"")
        #expect(CSVText.csvField("A\nB") == "\"A\nB\"")
        #expect(CSVText.csvField("=1,2") == "\"'=1,2\"")

        let table = ExportTable(rows: [
            ExportRow(day: DayKey("2026-12-22"), code: "=cmd", seconds: 900, quarterHours: 1),
            ExportRow(day: DayKey("2026-12-22"), code: "A,B", seconds: 1800, quarterHours: 2),
            ExportRow(day: DayKey("2026-12-22"), code: "-3", seconds: 2700, quarterHours: 3),
        ], days: [DayKey("2026-12-22")], unconfirmedDays: [])
        #expect(table.csv == """
        Date,Code,Hours
        2026-12-22,'=cmd,0.25
        2026-12-22,"A,B",0.5
        2026-12-22,'-3,0.75
        """)
        #expect(table.hoursTextForTest == ["0.25", "0.5", "0.75"])
        #expect(table.tableText == """
        Date\tCode\tHours
        2026-12-22\t'=cmd\t0.25
        2026-12-22\tA,B\t0.5
        2026-12-22\t'-3\t0.75
        """)
        #expect(CSVText.tsvField("A\tB\nC") == "A B C")
    }

    @Test func testWeekAndMonthRanges() throws {
        let cal = utcCalendar()
        let date = utcDate(2026, 12, 22, 12, 0, calendar: cal)
        let week = ExportCalendar.range(period: .week, containing: date, calendar: cal)
        #expect(week.days.count == 7)
        #expect(week.days.first == DayKey("2026-12-21"))
        #expect(week.days.last == DayKey("2026-12-27"))

        let month = ExportCalendar.range(period: .month, containing: date, calendar: cal)
        #expect(month.days.count == 31)
        #expect(month.days.first == DayKey("2026-12-01"))
        #expect(month.days.last == DayKey("2026-12-31"))

        let january = ExportCalendar.range(period: .month,
                                           containing: utcDate(2027, 1, 15, 12, 0, calendar: cal),
                                           calendar: cal)
        #expect(january.days.first == DayKey("2027-01-01"))
        #expect(january.days.last == DayKey("2027-01-31"))
        #expect(january.days.count == 31)
    }

    @MainActor
    @Test func testExportModelLoadsOlderMonthOffWindow() async throws {
        let cal = utcCalendar()
        let now = utcDate(2026, 12, 22, 12, 0, calendar: cal)
        let rig = try await TestRig(readers: [], now: now, windowDays: 1)
        defer { rig.cleanup() }
        let olderDay = DayKey("2026-12-10")
        let interval = try #require(olderDay.interval(calendar: cal))
        let event = utcDate(2026, 12, 10, 10, 0, calendar: cal)
        try await rig.store.replaceEvidence([
            Evidence(id: "e1", kind: .commit, start: event, project: "ORCH", machine: "TestMac"),
        ], kinds: [.commit], in: interval)
        await rig.model.refresh()

        let export = ExportScreenModel(model: rig.model,
                                       referenceDate: utcDate(2026, 12, 15, 12, 0, calendar: cal))
        export.period = .month
        await export.load()
        let table = try #require(export.table)
        #expect(table.rows.contains { $0.day == olderDay && $0.code == "ORCH" })
        #expect(table.rows.allSatisfy { $0.day.description.hasPrefix("2026-12-") })
        #expect(table.warning != nil)
        #expect(rig.model.results.count == 1)
    }
}

private extension ExportTable {
    var hoursTextForTest: [String] {
        rows.map(\.hoursText)
    }
}
