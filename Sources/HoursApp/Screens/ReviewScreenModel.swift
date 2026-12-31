import Foundation
import HoursCore
import Observation

/// State for the review window. All decisions live here or in the plain types it calls.
@MainActor
@Observable
public final class ReviewScreenModel {
    public let model: AppModel

    public private(set) var olderResults: [DayKey: DayResult] = [:]
    public private(set) var selectedDay: DayKey?
    public private(set) var selectedAllocation: Allocation?
    public var showNotCounted = false
    public private(set) var evidence: [Evidence] = []
    public private(set) var evidenceLoading = false
    public private(set) var loadingOlder = false
    public private(set) var busy = false
    public private(set) var errorMessage: String?
    public private(set) var alwaysRuleProject: String?
    public private(set) var alwaysRuleCode: String?

    @ObservationIgnored private var undoStack: [DayKey: [UndoEntry]] = [:]

    private struct UndoEntry {
        let previous: [Correction]
        let plan: CorrectionPlan
    }

    public init(model: AppModel) {
        self.model = model
    }

    // MARK: - Data

    /// Model results for the last 35 days plus any older results loaded on demand.
    public var results: [DayResult] {
        var byDay = olderResults
        for (day, result) in model.results {
            byDay[day] = result
        }
        return byDay.values.sorted { $0.day > $1.day }
    }

    public var summaries: [ReviewDaySummary] {
        ReviewSummaries.summaries(from: results)
    }

    public var selectedResult: DayResult? {
        guard let day = selectedDay else { return nil }
        return model.result(for: day) ?? olderResults[day]
    }

    public var selectedIsConfirmed: Bool {
        selectedResult?.confirmedAt != nil
    }

    public var codeTotals: [CodeTotal] {
        guard let result = selectedResult else { return [] }
        return ReviewTotals.byCode(for: result, codeOrder: model.codes.map(\.code))
    }

    public var timeline: [Allocation] {
        guard let result = selectedResult else { return [] }
        return ReviewTimeline.visibleAllocations(for: result, showNotCounted: showNotCounted)
    }

    public var evidenceItems: [EvidenceItem] {
        EvidenceLines.items(for: evidence, currentMachine: model.machine)
    }

    public var canUndo: Bool {
        guard let day = selectedDay else { return false }
        return !(undoStack[day]?.isEmpty ?? true)
    }

    public var alwaysRuleSuggestion: RuleForm? {
        guard let project = alwaysRuleProject else { return nil }
        return RuleForm.alwaysRule(project: project, code: alwaysRuleCode)
    }

    // MARK: - Selection

    public func ensureInitialSelection() {
        guard selectedDay == nil || selectedResult == nil else { return }
        if let first = summaries.first(where: { $0.state == .needsReview }) ?? summaries.first {
            select(first.day)
        }
    }

    public func select(_ day: DayKey?) {
        if selectedDay != day {
            selectedAllocation = nil
            evidence = []
            alwaysRuleProject = nil
            alwaysRuleCode = nil
        }
        selectedDay = day
        errorMessage = nil
    }

    public func loadSelectedIfNeeded() async {
        guard let day = selectedDay, selectedResult == nil else { return }
        do {
            let loaded = try await model.calculate(days: [day])
            for result in loaded {
                if model.result(for: result.day) == nil {
                    olderResults[result.day] = result
                }
            }
        } catch {
            errorMessage = Self.message(for: error)
        }
    }

    public func loadOlder() async {
        guard !loadingOlder else { return }
        loadingOlder = true
        defer { loadingOlder = false }
        let oldest = results.map(\.day).min() ?? model.today
        guard let interval = oldest.interval(calendar: model.calendar),
              let endDate = model.calendar.date(byAdding: .day, value: -1, to: interval.start),
              let startDate = model.calendar.date(byAdding: .day, value: -31, to: interval.start) else { return }
        let start = DayKey(startDate, calendar: model.calendar)
        let end = DayKey(endDate, calendar: model.calendar)
        do {
            let loaded = try await model.results(from: start, through: end)
            for result in loaded where model.result(for: result.day) == nil {
                olderResults[result.day] = result
            }
            errorMessage = nil
        } catch {
            errorMessage = Self.message(for: error)
        }
    }

    public func selectAllocation(_ allocation: Allocation?) async {
        selectedAllocation = allocation
        evidence = []
        errorMessage = nil
        guard let allocation else { return }
        evidenceLoading = true
        defer { evidenceLoading = false }
        do {
            let found = try await model.evidence(for: allocation)
            if selectedAllocation == allocation {
                evidence = found
            }
        } catch {
            errorMessage = Self.message(for: error)
        }
    }

    // MARK: - Corrections

    public func changeCode(of allocation: Allocation, to code: String) async {
        guard let correction = CorrectionMath.changeCode(start: allocation.start, end: allocation.end, code: code) else {
            return
        }
        await apply(pieces: [CorrectionPiece(start: correction.start, end: correction.end, code: correction.code)],
                    interval: DateInterval(start: allocation.start, end: allocation.end),
                    project: allocation.project, suggestedCode: correction.code)
    }

    public func markNotWork(_ allocation: Allocation) async {
        guard let correction = CorrectionMath.markNotWork(start: allocation.start, end: allocation.end) else {
            return
        }
        await apply(pieces: [CorrectionPiece(start: correction.start, end: correction.end, code: nil)],
                    interval: DateInterval(start: allocation.start, end: allocation.end),
                    project: allocation.project, suggestedCode: nil)
    }

    public func split(_ allocation: Allocation, at date: Date, leftCode: String?, rightCode: String?) async {
        guard let pair = CorrectionMath.split(start: allocation.start, end: allocation.end, at: date,
                                               leftCode: leftCode, rightCode: rightCode) else {
            errorMessage = "Choose a time inside the piece"
            return
        }
        await apply(pieces: [
            CorrectionPiece(start: pair.left.start, end: pair.left.end, code: pair.left.code),
            CorrectionPiece(start: pair.right.start, end: pair.right.end, code: pair.right.code),
        ], interval: DateInterval(start: allocation.start, end: allocation.end),
           project: allocation.project, suggestedCode: rightCode ?? leftCode)
    }

    public func addTime(start: Date, end: Date, code: String) async {
        guard let day = selectedDay else { return }
        let existing = selectedResult?.allocations ?? []
        if let problem = CorrectionMath.addedTimeProblem(start: start, end: end, day: day,
                                                         existing: existing, calendar: model.calendar) {
            errorMessage = problem
            return
        }
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorMessage = "Choose a code"
            return
        }
        await apply(pieces: [CorrectionPiece(start: start, end: end, code: trimmed)],
                    interval: DateInterval(start: start, end: end), project: nil, suggestedCode: trimmed)
    }

    private func apply(pieces: [CorrectionPiece], interval: DateInterval,
                       project: String?, suggestedCode: String?) async {
        guard let day = selectedDay else { return }
        guard let result = selectedResult, result.confirmedAt == nil else {
            errorMessage = "This day is confirmed. Reopen it to change it."
            return
        }
        busy = true
        defer { busy = false }
        do {
            let existing = try await model.corrections(in: day)
            let previous = existing.filter { CorrectionPlanner.overlaps($0, interval: interval) }
            let plan = CorrectionPlanner.replace(interval: interval, pieces: pieces, existing: existing)
            guard !plan.isEmpty else { return }
            try await model.applyCorrectionPlan(plan)
            try await reloadIfOlder(day)
            undoStack[day, default: []].append(UndoEntry(previous: previous, plan: plan))
            selectedAllocation = nil
            evidence = []
            errorMessage = nil
            if let project, !project.isEmpty {
                alwaysRuleProject = project
                alwaysRuleCode = suggestedCode
            } else {
                alwaysRuleProject = nil
                alwaysRuleCode = nil
            }
        } catch {
            errorMessage = Self.message(for: error)
        }
    }

    public func undo() async {
        guard let day = selectedDay, var stack = undoStack[day], let entry = stack.last else { return }
        guard let result = selectedResult, result.confirmedAt == nil else {
            errorMessage = "This day is confirmed. Reopen it to change it."
            return
        }
        busy = true
        defer { busy = false }
        let undoPlan = CorrectionPlanner.undo(previous: entry.previous, plan: entry.plan)
        do {
            try await model.applyCorrectionPlan(undoPlan)
            try await reloadIfOlder(day)
            stack.removeLast()
            undoStack[day] = stack
            selectedAllocation = nil
            evidence = []
            alwaysRuleProject = nil
            alwaysRuleCode = nil
            errorMessage = nil
        } catch {
            errorMessage = Self.message(for: error)
        }
    }

    // MARK: - Confirm

    public func confirmSelectedDay() async {
        guard let day = selectedDay, let result = selectedResult, result.confirmedAt == nil else { return }
        busy = true
        defer { busy = false }
        do {
            try await model.confirm(day: day)
            try await reloadIfOlder(day)
            errorMessage = nil
        } catch {
            errorMessage = Self.message(for: error)
        }
    }

    public func reopenSelectedDay() async {
        guard let day = selectedDay, selectedResult?.confirmedAt != nil else { return }
        busy = true
        defer { busy = false }
        do {
            try await model.unconfirm(day: day)
            try await reloadIfOlder(day)
            errorMessage = nil
        } catch {
            errorMessage = Self.message(for: error)
        }
    }

    private func reloadIfOlder(_ day: DayKey) async throws {
        guard model.result(for: day) == nil else { return }
        let loaded = try await model.calculate(days: [day])
        for result in loaded {
            olderResults[result.day] = result
        }
    }

    private static func message(for error: Error) -> String {
        let text = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        return String(text.prefix(200))
    }
}
