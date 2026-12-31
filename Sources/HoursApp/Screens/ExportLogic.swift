import Foundation
import HoursCore
import Observation

public enum ExportPeriod: String, CaseIterable, Sendable, Identifiable {
    case week
    case month

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .week: return "Week"
        case .month: return "Month"
        }
    }
}

public struct ExportRange: Sendable, Equatable {
    public let period: ExportPeriod
    public let days: [DayKey]

    public var start: DayKey? { days.first }
    public var end: DayKey? { days.last }

    public init(period: ExportPeriod, days: [DayKey]) {
        self.period = period
        self.days = days
    }
}

public enum ExportCalendar {
    public static func range(period: ExportPeriod, containing date: Date, calendar: Calendar) -> ExportRange {
        let interval: DateInterval?
        switch period {
        case .week: interval = calendar.dateInterval(of: .weekOfYear, for: date)
        case .month: interval = calendar.dateInterval(of: .month, for: date)
        }
        guard let interval else { return ExportRange(period: period, days: []) }
        var days: [DayKey] = []
        var cursor = interval.start
        while cursor < interval.end {
            days.append(DayKey(cursor, calendar: calendar))
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor), next > cursor else { break }
            cursor = next
        }
        return ExportRange(period: period, days: days)
    }
}

public struct RoundedCode: Sendable, Equatable {
    public let code: String
    public let seconds: TimeInterval
    public let quarterHours: Int

    public init(code: String, seconds: TimeInterval, quarterHours: Int) {
        self.code = code
        self.seconds = seconds
        self.quarterHours = quarterHours
    }
}

public enum QuarterHourRounding {
    /// Rounds each code to a quarter hour by largest remainder, so the day's rounded total is
    /// the day's true total rounded to the nearest quarter hour.
    public static func round(totals: [String: TimeInterval], codeOrder: [String] = []) -> [RoundedCode] {
        let order = codeOrder.enumerated().reduce(into: [String: Int]()) { map, item in
            if map[item.element] == nil { map[item.element] = item.offset }
        }
        let codes = totals.keys.filter { (totals[$0] ?? 0) > 0 }.sorted { a, b in
            let ia = order[a] ?? Int.max
            let ib = order[b] ?? Int.max
            if ia != ib { return ia < ib }
            return a < b
        }
        guard !codes.isEmpty else { return [] }
        let seconds = codes.map { max(0, totals[$0] ?? 0) }
        let exactUnits = seconds.map { $0 / 900.0 }
        let floors = exactUnits.map { Int($0.rounded(.down)) }
        let target = Int(exactUnits.reduce(0, +).rounded())
        var units = floors
        var remaining = max(0, target - floors.reduce(0, +))
        let fractions = zip(exactUnits, floors).map { $0 - Double($1) }
        let ranking = codes.indices.sorted { a, b in
            let difference = fractions[a] - fractions[b]
            if abs(difference) > 1e-9 { return difference > 0 }
            return a < b
        }
        for index in ranking where remaining > 0 {
            units[index] += 1
            remaining -= 1
        }
        return codes.indices.map { index in
            RoundedCode(code: codes[index], seconds: seconds[index], quarterHours: units[index])
        }
    }
}

public struct ExportRow: Sendable, Equatable, Identifiable {
    public let day: DayKey
    public let code: String
    public let seconds: TimeInterval
    public let quarterHours: Int

    public var id: String { "\(day.description)|\(code)" }
    public var hours: Double { Double(quarterHours) / 4 }

    /// Quarter-hour hours written so 0.25, 0.5 and 0.75 stay exact.
    public var hoursText: String {
        let value = max(0, quarterHours)
        let whole = value / 4
        switch value % 4 {
        case 0: return "\(whole).0"
        case 1: return "\(whole).25"
        case 2: return "\(whole).5"
        default: return "\(whole).75"
        }
    }

    public init(day: DayKey, code: String, seconds: TimeInterval, quarterHours: Int) {
        self.day = day
        self.code = code
        self.seconds = seconds
        self.quarterHours = quarterHours
    }
}

public enum CSVText {
    /// Prefixes text that a spreadsheet would run as a formula with an apostrophe.
    public static func sanitizeFormula(_ text: String) -> String {
        guard let first = text.first, "=+-@".contains(first) else { return text }
        return "'" + text
    }

    public static func csvField(_ text: String) -> String {
        let safe = sanitizeFormula(text)
        if safe.contains(",") || safe.contains("\"") || safe.contains("\n") || safe.contains("\r") {
            return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return safe
    }

    public static func tsvField(_ text: String) -> String {
        sanitizeFormula(text)
            .replacingOccurrences(of: "\t", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }
}

public struct ExportTable: Sendable, Equatable {
    public let rows: [ExportRow]
    public let days: [DayKey]
    public let unconfirmedDays: [DayKey]

    public init(rows: [ExportRow], days: [DayKey], unconfirmedDays: [DayKey]) {
        self.rows = rows
        self.days = days
        self.unconfirmedDays = unconfirmedDays
    }

    public var warning: String? {
        guard !unconfirmedDays.isEmpty else { return nil }
        let count = unconfirmedDays.count
        return count == 1 ? "1 day is not confirmed." : "\(count) days are not confirmed."
    }

    public var csv: String {
        var lines = ["Date,Code,Hours"]
        for row in rows {
            let fields = [CSVText.csvField(row.day.description), CSVText.csvField(row.code), row.hoursText]
            lines.append(fields.joined(separator: ","))
        }
        return lines.joined(separator: "\n")
    }

    public var tableText: String {
        var lines = [["Date", "Code", "Hours"].joined(separator: "\t")]
        for row in rows {
            let fields = [CSVText.tsvField(row.day.description), CSVText.tsvField(row.code), row.hoursText]
            lines.append(fields.joined(separator: "\t"))
        }
        return lines.joined(separator: "\n")
    }
}

public enum ExportBuilder {
    /// Builds day and code rows from assigned time only. `days` controls the range and order.
    public static func build(results: [DayResult], days: [DayKey], codeOrder: [String] = []) -> ExportTable {
        var byDay: [DayKey: DayResult] = [:]
        for result in results {
            byDay[result.day] = result
        }
        let orderedDays = days.sorted()
        var rows: [ExportRow] = []
        var unconfirmed: [DayKey] = []
        for day in orderedDays {
            guard let result = byDay[day] else { continue }
            // Days with nothing to book or review need no confirming.
            if result.confirmedAt == nil, result.allocations.contains(where: { $0.status != .ignored }) {
                unconfirmed.append(day)
            }
            let rounded = QuarterHourRounding.round(totals: result.totals, codeOrder: codeOrder)
            for item in rounded where item.quarterHours > 0 {
                rows.append(ExportRow(day: day, code: item.code, seconds: item.seconds,
                                      quarterHours: item.quarterHours))
            }
        }
        return ExportTable(rows: rows, days: orderedDays, unconfirmedDays: unconfirmed)
    }
}

@MainActor
@Observable
public final class ExportScreenModel {
    public let model: AppModel
    public var period: ExportPeriod = .week
    public var referenceDate: Date

    public private(set) var table: ExportTable?
    public private(set) var isLoading = false
    public private(set) var errorMessage: String?

    @ObservationIgnored private var generation = 0

    public init(model: AppModel, referenceDate: Date? = nil) {
        self.model = model
        self.referenceDate = referenceDate ?? model.clock.now
    }

    public var range: ExportRange {
        ExportCalendar.range(period: period, containing: referenceDate, calendar: model.calendar)
    }

    public func load() async {
        generation += 1
        let current = generation
        let range = self.range
        guard let start = range.start, let end = range.end else {
            table = ExportTable(rows: [], days: [], unconfirmedDays: [])
            errorMessage = nil
            isLoading = false
            return
        }
        isLoading = true
        do {
            let results = try await model.results(from: start, through: end)
            guard current == generation else { return }
            table = ExportBuilder.build(results: results, days: range.days,
                                        codeOrder: model.codes.map(\.code))
            errorMessage = nil
            isLoading = false
        } catch {
            guard current == generation else { return }
            let text = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            errorMessage = String(text.prefix(200))
            isLoading = false
        }
    }
}
