import Foundation

public enum Confidence: String, Codable, Sendable, CaseIterable, Comparable {
    case low, medium, high
    public static func < (a: Self, b: Self) -> Bool { allCases.firstIndex(of: a)! < allCases.firstIndex(of: b)! }
}

/// A calendar day in the user's time zone, written "2026-12-22".
public struct DayKey: Codable, Sendable, Hashable, Comparable, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
    public init(_ date: Date, calendar: Calendar) {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        description = String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }
    public static func < (a: Self, b: Self) -> Bool { a.description < b.description }
    public init(from decoder: Decoder) throws { description = try decoder.singleValueContainer().decode(String.self) }
    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(description)
    }
    /// Midnight to midnight; 23 or 25 hours long when the clocks change.
    public func interval(calendar: Calendar) -> DateInterval? {
        let p = description.split(separator: "-").compactMap { Int($0) }
        guard p.count == 3, let d = calendar.date(from: DateComponents(year: p[0], month: p[1], day: p[2])) else { return nil }
        return calendar.dateInterval(of: .day, for: d)
    }
}

/// A stretch of time the engine believes was spent on one project. Blocks never overlap.
public struct WorkBlock: Codable, Sendable, Hashable {
    public var start: Date
    public var end: Date
    /// Nil when the user was at a Mac but nothing says what for.
    public var project: String?
    public var confidence: Confidence
    /// Plain-English reason, such as "Call" or "3 commits, 5 prompts".
    public var reason: String
    public var evidenceIDs: [String]

    public init(start: Date, end: Date, project: String?, confidence: Confidence, reason: String, evidenceIDs: [String]) {
        self.start = start
        self.end = end
        self.project = project
        self.confidence = confidence
        self.reason = reason
        self.evidenceIDs = evidenceIDs
    }
}

/// A piece of a work block after rules ran. One block can yield several.
public struct Allocation: Codable, Sendable, Hashable {
    public enum Status: String, Codable, Sendable { case assigned, review, ignored }
    public var start: Date
    public var end: Date
    public var project: String?
    public var code: String?
    public var status: Status
    public var confidence: Confidence
    public var ruleID: UUID?
    /// Why it landed here: the rule's name, "Default for ORCH", "Corrected by you" or "No rule or code".
    public var decidedBy: String
    public var reason: String
    public var evidenceIDs: [String]

    public init(start: Date, end: Date, project: String?, code: String?, status: Status, confidence: Confidence,
                ruleID: UUID? = nil, decidedBy: String, reason: String, evidenceIDs: [String]) {
        self.start = start
        self.end = end
        self.project = project
        self.code = code
        self.status = status
        self.confidence = confidence
        self.ruleID = ruleID
        self.decidedBy = decidedBy
        self.reason = reason
        self.evidenceIDs = evidenceIDs
    }
    public var duration: TimeInterval { end.timeIntervalSince(start) }
}

/// A change the user made in the review window. Always beats evidence and rules.
public struct Correction: Codable, Sendable, Hashable, Identifiable {
    public var id: UUID
    public var start: Date
    public var end: Date
    /// The code to book, or nil for "not work".
    public var code: String?
    public init(id: UUID = UUID(), start: Date, end: Date, code: String?) {
        self.id = id
        self.start = start
        self.end = end
        self.code = code
    }
}

public struct DayResult: Codable, Sendable, Hashable, Identifiable {
    public var day: DayKey
    public var allocations: [Allocation]
    /// When the user confirmed the day. Confirmed days are never recalculated.
    public var confirmedAt: Date?
    public var id: DayKey { day }
    public init(day: DayKey, allocations: [Allocation], confirmedAt: Date? = nil) {
        self.day = day
        self.allocations = allocations
        self.confirmedAt = confirmedAt
    }
    /// Seconds per code, assigned time only.
    public var totals: [String: TimeInterval] {
        allocations.reduce(into: [:]) { t, a in
            if a.status == .assigned, let c = a.code { t[c, default: 0] += a.duration }
        }
    }
}
