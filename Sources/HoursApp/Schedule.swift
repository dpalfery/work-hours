import Foundation

/// Decides when the daily run is due. Pure, so the clock and calendar can be tested.
public enum Schedule {
    /// True when the most recent scheduled time at or before `now` is after `lastRun`.
    /// A nil `lastRun` (first launch) is always due. A Mac asleep at the scheduled time
    /// runs at the next check because that scheduled time is still after the last run.
    public static func isRunDue(now: Date, lastRun: Date?, runTimeMinutes: Int, calendar: Calendar) -> Bool {
        guard let lastRun else { return true }
        return latestScheduled(before: now, runTimeMinutes: runTimeMinutes, calendar: calendar) > lastRun
    }

    /// The most recent occurrence of the daily time at or before `now`.
    public static func latestScheduled(before now: Date, runTimeMinutes: Int, calendar: Calendar) -> Date {
        let minutes = ((runTimeMinutes % 1440) + 1440) % 1440
        let startOfToday = calendar.startOfDay(for: now)
        if let today = scheduled(on: startOfToday, minutes: minutes, calendar: calendar), today <= now {
            return today
        }
        let previousDay = calendar.date(byAdding: .day, value: -1, to: startOfToday) ?? startOfToday
        return scheduled(on: previousDay, minutes: minutes, calendar: calendar)
            ?? previousDay.addingTimeInterval(TimeInterval(minutes * 60))
    }

    private static func scheduled(on day: Date, minutes: Int, calendar: Calendar) -> Date? {
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        var components = DateComponents()
        components.year = parts.year
        components.month = parts.month
        components.day = parts.day
        components.hour = minutes / 60
        components.minute = minutes % 60
        components.second = 0
        return calendar.date(from: components)
    }
}
