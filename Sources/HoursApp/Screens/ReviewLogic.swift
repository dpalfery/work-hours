import Foundation
import HoursCore

/// State of one day in the review list.
public enum ReviewDayState: String, Sendable, Equatable {
    case needsReview
    case ready
    case confirmed
    /// Nothing to book or check.
    case empty

    public var label: String {
        switch self {
        case .needsReview: return "Needs review"
        case .ready: return "Ready"
        case .confirmed: return "Confirmed"
        case .empty: return "No work found"
        }
    }
}

public struct ReviewDaySummary: Sendable, Equatable, Identifiable {
    public let day: DayKey
    public let total: TimeInterval
    public let state: ReviewDayState

    public var id: DayKey { day }

    public init(day: DayKey, total: TimeInterval, state: ReviewDayState) {
        self.day = day
        self.total = total
        self.state = state
    }

    public init(result: DayResult) {
        self.day = result.day
        self.total = ReviewSummaries.assignedTotal(for: result)
        self.state = ReviewSummaries.state(for: result)
    }
}

public enum ReviewSummaries {
    public static func assignedTotal(for result: DayResult) -> TimeInterval {
        result.totals.values.reduce(0, +)
    }

    public static func state(for result: DayResult) -> ReviewDayState {
        if result.confirmedAt != nil { return .confirmed }
        if result.allocations.contains(where: { $0.status == .review }) { return .needsReview }
        return result.allocations.contains { $0.status == .assigned } ? .ready : .empty
    }

    public static func summaries(from results: [DayResult]) -> [ReviewDaySummary] {
        results.map(ReviewDaySummary.init(result:)).sorted { $0.day > $1.day }
    }
}

public struct CodeTotal: Sendable, Equatable, Identifiable {
    public let code: String
    public let total: TimeInterval
    public let high: TimeInterval
    public let medium: TimeInterval
    public let low: TimeInterval

    public var id: String { code }

    public init(code: String, total: TimeInterval, high: TimeInterval, medium: TimeInterval, low: TimeInterval) {
        self.code = code
        self.total = total
        self.high = high
        self.medium = medium
        self.low = low
    }

    public func seconds(for confidence: Confidence) -> TimeInterval {
        switch confidence {
        case .high: return high
        case .medium: return medium
        case .low: return low
        }
    }
}

public enum ReviewTotals {
    /// Assigned time per code, with the confidence breakdown, in `codeOrder` then alphabetical.
    public static func byCode(for result: DayResult, codeOrder: [String] = []) -> [CodeTotal] {
        var totals: [String: (total: TimeInterval, high: TimeInterval, medium: TimeInterval, low: TimeInterval)] = [:]
        for allocation in result.allocations where allocation.status == .assigned {
            guard let code = allocation.code else { continue }
            var entry = totals[code] ?? (0, 0, 0, 0)
            entry.total += allocation.duration
            switch allocation.confidence {
            case .high: entry.high += allocation.duration
            case .medium: entry.medium += allocation.duration
            case .low: entry.low += allocation.duration
            }
            totals[code] = entry
        }
        let order = codeOrder.enumerated().reduce(into: [String: Int]()) { map, item in
            if map[item.element] == nil { map[item.element] = item.offset }
        }
        let codes = totals.keys.sorted { a, b in
            let ia = order[a] ?? Int.max
            let ib = order[b] ?? Int.max
            if ia != ib { return ia < ib }
            return a < b
        }
        return codes.compactMap { code in
            guard let entry = totals[code] else { return nil }
            return CodeTotal(code: code, total: entry.total, high: entry.high,
                             medium: entry.medium, low: entry.low)
        }
    }
}

public enum ReviewTimeline {
    public static func isNotCounted(_ allocation: Allocation) -> Bool {
        allocation.status == .ignored
    }

    /// Allocations in time order; not-counted pieces are hidden unless `showNotCounted`.
    public static func visibleAllocations(for result: DayResult, showNotCounted: Bool) -> [Allocation] {
        result.allocations
            .filter { showNotCounted || !isNotCounted($0) }
            .sorted { a, b in
                if a.start != b.start { return a.start < b.start }
                if a.end != b.end { return a.end < b.end }
                if (a.code ?? "") != (b.code ?? "") { return (a.code ?? "") < (b.code ?? "") }
                return a.decidedBy < b.decidedBy
            }
    }

    public static func whyText(for allocation: Allocation) -> String {
        let reason = allocation.reason
        return reason.isEmpty || reason == allocation.decidedBy ? allocation.decidedBy : "\(allocation.decidedBy) · \(reason)"
    }

    public static func codeText(for allocation: Allocation) -> String {
        if let code = allocation.code { return code }
        return allocation.status == .review ? "Review" : "Not counted"
    }
}

public struct EvidenceItem: Sendable, Equatable, Identifiable {
    public let id: String
    public let kind: Evidence.Kind
    public let kindLabel: String
    public let start: Date
    public let end: Date
    public let detail: String
    public let hasLocalDetail: Bool

    public init(id: String, kind: Evidence.Kind, kindLabel: String, start: Date, end: Date,
                detail: String, hasLocalDetail: Bool) {
        self.id = id
        self.kind = kind
        self.kindLabel = kindLabel
        self.start = start
        self.end = end
        self.detail = detail
        self.hasLocalDetail = hasLocalDetail
    }
}

public enum EvidenceLines {
    public static func detailText(for evidence: Evidence, currentMachine: String) -> String {
        if let detail = evidence.localDetail, !detail.isEmpty { return detail }
        if evidence.machine == Evidence.elsewhere { return "Seen on another Mac" }
        if evidence.machine == currentMachine || evidence.machine.isEmpty { return "Seen on this Mac" }
        return "Seen on \(evidence.machine)"
    }

    public static func kindLabel(_ kind: Evidence.Kind) -> String {
        switch kind {
        case .commit: return "Commit"
        case .gitAction: return "Git action"
        case .prompt: return "Prompt"
        case .agentActivity: return "Agent activity"
        case .call: return "Call"
        case .callTail: return "Call tail"
        case .journalMeeting: return "Journal meeting"
        case .journalNote: return "Journal note"
        case .plannedMeeting: return "Planned meeting"
        case .fileEdit: return "File edit"
        case .fileShared: return "Shared file"
        case .webVisit: return "Web visit"
        case .appFocus: return "App activity"
        }
    }

    public static func items(for evidence: [Evidence], currentMachine: String) -> [EvidenceItem] {
        evidence.map { item in
            EvidenceItem(id: item.id, kind: item.kind, kindLabel: kindLabel(item.kind),
                         start: item.start, end: item.end,
                         detail: detailText(for: item, currentMachine: currentMachine),
                         hasLocalDetail: !(item.localDetail ?? "").isEmpty)
        }
    }
}

public enum CorrectionMath {
    public static func changeCode(start: Date, end: Date, code: String) -> Correction? {
        guard end > start, !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return Correction(start: start, end: end, code: code)
    }

    public static func markNotWork(start: Date, end: Date) -> Correction? {
        guard end > start else { return nil }
        return Correction(start: start, end: end, code: nil)
    }

    /// Splits `start..<end` at `split` into two corrections. Returns nil unless the split is inside.
    public static func split(start: Date, end: Date, at split: Date,
                             leftCode: String?, rightCode: String?) -> (left: Correction, right: Correction)? {
        guard start < split, split < end else { return nil }
        return (Correction(start: start, end: split, code: leftCode),
                Correction(start: split, end: end, code: rightCode))
    }

    /// Why time cannot be added, or nil when it can.
    public static func addedTimeProblem(start: Date, end: Date, day: DayKey,
                                        existing: [Allocation], calendar: Calendar) -> String? {
        guard end > start else { return "End must be after start" }
        guard let interval = day.interval(calendar: calendar) else { return "Invalid day" }
        guard start >= interval.start, end <= interval.end else { return "Time must be on this day" }
        if existing.contains(where: { start < $0.end && end > $0.start }) {
            return "Time overlaps another piece"
        }
        return nil
    }

    public static func defaultTime(on day: DayKey, hour: Int, minute: Int = 0, calendar: Calendar) -> Date? {
        guard let interval = day.interval(calendar: calendar) else { return nil }
        return calendar.date(byAdding: .minute, value: hour * 60 + minute, to: interval.start)
    }
}

public struct CorrectionPiece: Sendable, Equatable {
    public var start: Date
    public var end: Date
    public var code: String?

    public init(start: Date, end: Date, code: String?) {
        self.start = start
        self.end = end
        self.code = code
    }
}

public struct CorrectionPlan: Sendable, Equatable {
    public var save: [Correction]
    public var delete: [UUID]

    public var isEmpty: Bool { save.isEmpty && delete.isEmpty }

    public init(save: [Correction] = [], delete: [UUID] = []) {
        self.save = save
        self.delete = delete
    }
}

public enum CorrectionPlanner {
    /// Replaces `interval` with `pieces`, keeping the parts of existing corrections outside it.
    /// Reuses old correction IDs where possible so an edit is a save, not a delete and recreate.
    public static func replace(interval: DateInterval, pieces: [CorrectionPiece],
                               existing: [Correction]) -> CorrectionPlan {
        let validPieces = pieces.filter { $0.end > $0.start }.sorted(by: pieceLess)
        let relevant = existing
            .filter { $0.end > $0.start && $0.end > interval.start && $0.start < interval.end }
            .sorted(by: correctionLess)
        var outputs: [CorrectionPiece] = []
        for correction in relevant {
            if correction.start < interval.start {
                let end = min(correction.end, interval.start)
                if correction.start < end {
                    outputs.append(CorrectionPiece(start: correction.start, end: end, code: correction.code))
                }
            }
            if correction.end > interval.end {
                let start = max(correction.start, interval.end)
                if start < correction.end {
                    outputs.append(CorrectionPiece(start: start, end: correction.end, code: correction.code))
                }
            }
        }
        outputs.append(contentsOf: validPieces)
        outputs.sort(by: pieceLess)

        var save: [Correction] = []
        for (index, piece) in outputs.enumerated() {
            let id = index < relevant.count ? relevant[index].id : UUID()
            let correction = Correction(id: id, start: piece.start, end: piece.end, code: piece.code)
            if let old = existing.first(where: { $0.id == id }), old == correction { continue }
            save.append(correction)
        }
        let deleted = outputs.count < relevant.count
            ? relevant.dropFirst(outputs.count).map(\.id)
            : []
        return CorrectionPlan(save: save, delete: Array(deleted))
    }

    /// The plan that puts back `previous` and removes corrections the plan created.
    public static func undo(previous: [Correction], plan: CorrectionPlan) -> CorrectionPlan {
        let previousIDs = Set(previous.map(\.id))
        let afterIDs = Set(plan.save.map(\.id))
        let delete = afterIDs.subtracting(previousIDs)
        return CorrectionPlan(save: previous.sorted(by: correctionLess), delete: Array(delete))
    }

    public static func overlaps(_ correction: Correction, interval: DateInterval) -> Bool {
        correction.end > correction.start && correction.end > interval.start && correction.start < interval.end
    }

    private static func pieceLess(_ a: CorrectionPiece, _ b: CorrectionPiece) -> Bool {
        if a.start != b.start { return a.start < b.start }
        if a.end != b.end { return a.end < b.end }
        return (a.code ?? "") < (b.code ?? "")
    }

    private static func correctionLess(_ a: Correction, _ b: Correction) -> Bool {
        if a.start != b.start { return a.start < b.start }
        if a.end != b.end { return a.end < b.end }
        if (a.code ?? "") != (b.code ?? "") { return (a.code ?? "") < (b.code ?? "") }
        return a.id.uuidString < b.id.uuidString
    }
}
