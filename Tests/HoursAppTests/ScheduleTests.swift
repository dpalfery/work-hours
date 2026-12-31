import Foundation
import Testing
@testable import HoursApp

final class ScheduleTests {
    private let calendar = utcCalendar()
    private let runTime = 7 * 60

    private func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
        utcDate(2026, 12, day, hour, minute, calendar: calendar)
    }

    @Test func testFirstLaunchIsDueBeforeRunTime() {
        #expect(Schedule.isRunDue(now: at(22, 6, 0), lastRun: nil,
                                        runTimeMinutes: runTime, calendar: calendar))
    }

    @Test func testNotDueBeforeScheduledTimeWhenAlreadyRanYesterday() {
        #expect(!(Schedule.isRunDue(now: at(22, 6, 59), lastRun: at(21, 7, 0),
                                         runTimeMinutes: runTime, calendar: calendar)))
    }

    @Test func testDueAtScheduledTime() {
        #expect(Schedule.isRunDue(now: at(22, 7, 0), lastRun: at(21, 7, 0),
                                        runTimeMinutes: runTime, calendar: calendar))
    }

    @Test func testNotDueAfterRunningToday() {
        #expect(!(Schedule.isRunDue(now: at(22, 18, 0), lastRun: at(22, 7, 0),
                                         runTimeMinutes: runTime, calendar: calendar)))
    }

    @Test func testSleepRunsAtNextChance() {
        // Mac asleep at 7:00 and wakes at 11:30.
        #expect(Schedule.isRunDue(now: at(22, 11, 30), lastRun: at(20, 7, 0),
                                        runTimeMinutes: runTime, calendar: calendar))
    }

    @Test func testRunsOnceAfterSleepThenNotAgainThatDay() {
        let now = at(22, 11, 30)
        #expect(Schedule.isRunDue(now: now, lastRun: at(20, 7, 0),
                                        runTimeMinutes: runTime, calendar: calendar))
        #expect(!(Schedule.isRunDue(now: now.addingTimeInterval(60), lastRun: now,
                                         runTimeMinutes: runTime, calendar: calendar)))
    }

    @Test func testClockMovedBackwardsDoesNotRunAgain() {
        // Ran at 08:00, then the clock was set back to 06:30 the same morning.
        #expect(!(Schedule.isRunDue(now: at(22, 6, 30), lastRun: at(22, 8, 0),
                                         runTimeMinutes: runTime, calendar: calendar)))
    }

    @Test func testClockMovedForwardsRunsWhenMissed() {
        // Ran at 06:00; the clock jumped forward past 07:00.
        let now = at(22, 7, 30)
        #expect(Schedule.isRunDue(now: now, lastRun: at(22, 6, 0),
                                        runTimeMinutes: runTime, calendar: calendar))
        #expect(!(Schedule.isRunDue(now: now.addingTimeInterval(60), lastRun: now,
                                         runTimeMinutes: runTime, calendar: calendar)))
    }

    @Test func testChangedRunTimeLaterDoesNotRunNow() {
        // Ran at 07:00, then the time was changed to 09:00 at 08:00.
        #expect(!(Schedule.isRunDue(now: at(22, 8, 0), lastRun: at(22, 7, 0),
                                         runTimeMinutes: 9 * 60, calendar: calendar)))
        // Next day at 09:00 it is due.
        #expect(Schedule.isRunDue(now: at(23, 9, 0), lastRun: at(22, 7, 0),
                                        runTimeMinutes: 9 * 60, calendar: calendar))
    }

    @Test func testChangedRunTimeEarlierDoesNotRunToday() {
        // Ran at 07:00, then the time was changed to 06:00 at 08:00.
        #expect(!(Schedule.isRunDue(now: at(22, 8, 0), lastRun: at(22, 7, 0),
                                         runTimeMinutes: 6 * 60, calendar: calendar)))
        #expect(!(Schedule.isRunDue(now: at(23, 5, 59), lastRun: at(22, 7, 0),
                                         runTimeMinutes: 6 * 60, calendar: calendar)))
        #expect(Schedule.isRunDue(now: at(23, 6, 0), lastRun: at(22, 7, 0),
                                        runTimeMinutes: 6 * 60, calendar: calendar))
    }

    @Test func testDaylightSavingChangeKeepsLocalRunTime() {
        var london = Calendar(identifier: .gregorian)
        london.timeZone = TimeZone(identifier: "Europe/London") ?? .gmt
        let before = london.date(from: DateComponents(year: 2026, month: 3, day: 28, hour: 7, minute: 0)) ?? Date()
        let after = london.date(from: DateComponents(year: 2026, month: 3, day: 29, hour: 7, minute: 0)) ?? Date()
        let earlier = london.date(from: DateComponents(year: 2026, month: 3, day: 29, hour: 6, minute: 59)) ?? Date()
        #expect(!(Schedule.isRunDue(now: earlier, lastRun: before,
                                         runTimeMinutes: 7 * 60, calendar: london)))
        #expect(Schedule.isRunDue(now: after, lastRun: before,
                                        runTimeMinutes: 7 * 60, calendar: london))
    }
}
