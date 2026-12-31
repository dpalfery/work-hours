import XCTest
@testable import HoursCore

final class HoursCoreTests: XCTestCase {
    func testFoldersMapToProjects() {
        let m = ProjectMatcher(TestSetup.projects)
        XCTAssertEqual(m.project(forFolder: "/Users/x/git/claude-worktree/paper-boat/foo"), "paper-boat")
        XCTAssertEqual(m.project(forFolder: "/Users/x/git/ELM/AirportAPIM"), "ELM")
        XCTAssertEqual(m.project(forFolder: "/Users/x/Library/CloudStorage/OneDrive-Contoso/Notes/Lark-insurance"), "LARK")
        XCTAssertEqual(m.project(forFolder: "/Users/x/git/personal/www.Rivera.com"), "repo:www.Rivera.com")
        XCTAssertNil(m.project(forFolder: "/private/tmp/paper-boat"))
        XCTAssertNil(m.project(forFolder: "/Users/x"))
    }

    func testSyncCopyDropsLocalDetail() {
        let e = Evidence(id: "a", kind: .webVisit, start: .now, project: "ELM", machine: "m", localDetail: "secret title")
        XCTAssertNil(e.forSync.localDetail)
        XCTAssertFalse(String(decoding: try! JSONEncoder().encode(e.forSync), as: UTF8.self).contains("secret"))
    }

    func testRuleRoundTrip() throws {
        let data = try JSONEncoder().encode(TestSetup.rules)
        XCTAssertEqual(try JSONDecoder().decode([Rule].self, from: data), TestSetup.rules)
    }

    func testDayIntervalHandlesClockChange() {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        XCTAssertEqual(DayKey("2026-11-01").interval(calendar: c)?.duration, 25 * 3600)
        XCTAssertEqual(DayKey("2026-12-22").interval(calendar: c)?.duration, 24 * 3600)
    }
}
