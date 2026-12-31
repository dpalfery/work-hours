import Foundation

public enum Defaults {
    /// Time at a Mac that nothing explains asks for review only inside these hours.
    public static let workday = Rule.Window(days: Weekday.workdays, from: "08:00", to: "18:00")
}
