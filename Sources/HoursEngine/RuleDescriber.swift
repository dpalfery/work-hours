import Foundation
import HoursCore

public enum RuleDescriber {
    /// Writes the rule as a short plain-English sentence.
    public static func sentence(for rule: Rule, codes: [TimeCode]) -> String {
        var text = subject(for: rule) + windowText(rule.when)
        switch rule.action {
        case .exclude:
            text += ": not counted."
        case .assign:
            text += ": " + assignText(rule, codes: codes) + "."
        }
        if !isAllDay(rule.when) {
            text += " " + outsideText(rule.outsideWindow)
        }
        return text
    }

    private static func subject(for rule: Rule) -> String {
        guard !rule.match.projects.isEmpty else { return "This rule" }
        return rule.match.projects.map { project in
            guard let first = project.first else { return project }
            return String(first).uppercased() + project.dropFirst()
        }.joined(separator: " or ")
    }

    private static func windowText(_ window: Rule.Window) -> String {
        let days = Set(window.days)
        let allDays = days.count == 7
        let allDayTime = window.from == nil && window.to == nil
        if allDays && allDayTime { return "" }

        let fromText = window.from.map { raw in
            TimeText.minutes(raw).map(timeText) ?? raw
        }
        let toText = window.to.map { raw in
            TimeText.minutes(raw).map(timeText) ?? raw
        }
        let time: String
        switch (fromText, toText) {
        case let (from?, to?): time = "\(from)–\(to)"
        case let (from?, nil): time = "from \(from)"
        case let (nil, to?): time = "until \(to)"
        case (nil, nil): time = ""
        }

        let dayText: String
        if days.isEmpty {
            dayText = "on no days"
        } else if days == Set(Weekday.workdays) {
            dayText = "on weekdays"
        } else if allDays {
            dayText = "every day"
        } else {
            let names = Weekday.allCases.filter { days.contains($0) }.map(dayName)
            let list: String
            if names.count == 1 {
                list = names[0]
            } else if names.count == 2 {
                list = names[0] + " and " + names[1]
            } else {
                list = names.dropLast().joined(separator: ", ") + " and " + (names.last ?? "")
            }
            dayText = "on " + list
        }

        if time.isEmpty { return " " + dayText }
        return " " + dayText + ", " + time
    }

    private static func assignText(_ rule: Rule, codes: [TimeCode]) -> String {
        if rule.assign.isEmpty {
            switch rule.leftover {
            case .review: return "everything needs review"
            case .ignore: return "nothing is counted"
            case .nextRule: return "everything follows the next rule"
            }
        }
        var parts: [String] = []
        var reachedUncapped = false
        for (index, step) in rule.assign.enumerated() {
            let name = codeName(step.code, codes: codes)
            if let cap = step.maxHoursPerDay {
                let prefix = index == 0 ? "first " : ""
                parts.append("\(prefix)\(capText(cap)) to \(name)")
            } else {
                let prefix = index == 0 ? "all time" : "the rest"
                parts.append("\(prefix) to \(name)")
                reachedUncapped = true
                break
            }
        }
        var text = parts.joined(separator: ", then ")
        if !reachedUncapped {
            let tail: String
            switch rule.leftover {
            case .review: tail = "anything more needs review"
            case .ignore: tail = "anything more isn't counted"
            case .nextRule: tail = "anything more follows the next rule"
            }
            text += ", then " + tail
        }
        return text
    }

    private static func outsideText(_ fallback: Rule.Fallback) -> String {
        switch fallback {
        case .ignore: return "Other times aren't counted."
        case .review: return "Other times need review."
        case .nextRule: return "Other times follow the next rule."
        }
    }

    private static func isAllDay(_ window: Rule.Window) -> Bool {
        Set(window.days).count == 7 && window.from == nil && window.to == nil
    }

    private static func codeName(_ code: String, codes: [TimeCode]) -> String {
        codes.first { $0.code == code }?.name ?? code
    }

    private static func dayName(_ day: Weekday) -> String {
        switch day {
        case .mon: return "Monday"
        case .tue: return "Tuesday"
        case .wed: return "Wednesday"
        case .thu: return "Thursday"
        case .fri: return "Friday"
        case .sat: return "Saturday"
        case .sun: return "Sunday"
        }
    }

    private static func timeText(_ minutes: Int) -> String {
        let hour24 = minutes / 60
        let minute = minutes % 60
        let suffix = hour24 < 12 ? "AM" : "PM"
        let hour = hour24 % 12 == 0 ? 12 : hour24 % 12
        let minuteText = minute < 10 ? "0\(minute)" : "\(minute)"
        return "\(hour):\(minuteText) \(suffix)"
    }

    private static func capText(_ value: Double) -> String {
        let formatted = String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), value)
        var trimmed = formatted
        while trimmed.last == "0" { trimmed.removeLast() }
        if trimmed.last == "." { trimmed.removeLast() }
        return "\(trimmed) h"
    }
}
