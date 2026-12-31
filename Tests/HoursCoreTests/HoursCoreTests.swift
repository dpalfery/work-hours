import Foundation
import Testing
@testable import HoursCore

final class HoursCoreTests {
    @Test func testFoldersMapToProjects() {
        let m = ProjectMatcher(TestSetup.projects)
        #expect(m.project(forFolder: "/Users/x/git/claude-worktree/paper-boat/foo") == "paper-boat")
        #expect(m.project(forFolder: "/Users/x/git/ELM/AirportAPIM") == "ELM")
        #expect(m.project(forFolder: "/Users/x/Library/CloudStorage/OneDrive-Contoso/Notes/Lark-insurance") == "LARK")
        #expect(m.project(forFolder: "/Users/x/git/personal/www.Rivera.com") == "repo:www.Rivera.com")
        #expect(m.project(forFolder: "/private/tmp/paper-boat") == nil)
        #expect(m.project(forFolder: "/Users/x") == nil)
    }

    @Test func testSyncCopyDropsLocalDetail() {
        let e = Evidence(id: "a", kind: .webVisit, start: .now, project: "ELM", machine: "m", localDetail: "secret title")
        #expect(e.forSync.localDetail == nil)
        #expect(!(String(decoding: try! JSONEncoder().encode(e.forSync), as: UTF8.self).contains("secret")))
    }

    @Test func testRuleRoundTrip() throws {
        let data = try JSONEncoder().encode(TestSetup.rules)
        #expect(try JSONDecoder().decode([Rule].self, from: data) == TestSetup.rules)
    }

    @Test func testDayIntervalHandlesClockChange() {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "America/New_York")!
        #expect(DayKey("2026-11-01").interval(calendar: c)?.duration == 25 * 3600.0)
        #expect(DayKey("2026-12-22").interval(calendar: c)?.duration == 24 * 3600.0)
    }
}
