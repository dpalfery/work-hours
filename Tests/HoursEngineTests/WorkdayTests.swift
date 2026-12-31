import XCTest
import HoursCore
@testable import HoursEngine

final class WorkdayTests: XCTestCase {
    private func calendar() -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }

    private func at(_ day: String, _ hour: Int, _ calendar: Calendar) -> Date {
        let parts = day.split(separator: "-").compactMap { Int($0) }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2],
                                                  hour: hour))!
    }

    func testEngineUsesTheWorkdayItIsGiven() {
        let cal = calendar()
        let day = DayKey("2026-12-22")
        let start = at("2026-12-22", 17, cal)
        let evidence = [
            Evidence(id: "f", kind: .appFocus, start: start, end: start.addingTimeInterval(7200),
                     project: nil, machine: "A", app: "com.example.App"),
        ]
        let eightToSix = Rule.Window(days: Weekday.workdays, from: "08:00", to: "18:00")
        let eightToEight = Rule.Window(days: Weekday.workdays, from: "08:00", to: "20:00")

        let first = Engine(calendar: cal, workday: eightToSix)
            .result(for: day, evidence: evidence, rules: [], codes: [], corrections: [])
        let reviewFirst = first.allocations.filter { $0.status == .review }
        let ignoredFirst = first.allocations.filter { $0.status == .ignored }
        XCTAssertEqual(reviewFirst.first?.end, at("2026-12-22", 18, cal))
        XCTAssertEqual(ignoredFirst.first?.decidedBy, "Outside working hours")

        let second = Engine(calendar: cal, workday: eightToEight)
            .result(for: day, evidence: evidence, rules: [], codes: [], corrections: [])
        let reviewSecond = second.allocations.filter { $0.status == .review }
        XCTAssertEqual(reviewSecond.count, 1)
        XCTAssertEqual(reviewSecond.first?.end, at("2026-12-22", 19, cal).addingTimeInterval(600))
        XCTAssertTrue(second.allocations.filter { $0.status == .ignored }.isEmpty)
    }

    func testWorkdayDaysDecideWhichDaysCount() {
        let cal = calendar()
        let day = DayKey("2026-12-22") // Tuesday
        let start = at("2026-12-22", 10, cal)
        let evidence = [
            Evidence(id: "f", kind: .appFocus, start: start, end: start.addingTimeInterval(3600),
                     project: nil, machine: "A", app: "com.example.App"),
        ]
        let weekendsOnly = Rule.Window(days: [.sat, .sun], from: "08:00", to: "18:00")
        let result = Engine(calendar: cal, workday: weekendsOnly)
            .result(for: day, evidence: evidence, rules: [], codes: [], corrections: [])
        XCTAssertTrue(result.allocations.allSatisfy { $0.status == .ignored })
    }
}
