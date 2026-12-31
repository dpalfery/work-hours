import Foundation
import HoursCore
import HoursEngine
import HoursStore

extension AppModel {
    /// Calculates results for any set of days from the store, off the main thread.
    public func calculate(days: [DayKey]) async throws -> [DayResult] {
        let store = self.store
        let calendar = self.calendar
        let workdayWindow = workday.window
        let unique = Array(Set(days)).sorted()
        return try await Task.detached(priority: .utility) { () -> [DayResult] in
            let rules = try await store.rules()
            let codes = try await store.codes()
            let engine = Engine(calendar: calendar, workday: workdayWindow)
            var results: [DayResult] = []
            for day in unique {
                guard let interval = day.interval(calendar: calendar) else { continue }
                if let confirmed = try await store.confirmed(day) {
                    results.append(confirmed)
                    continue
                }
                let evidence = try await store.evidence(in: interval)
                let corrections = try await store.corrections(in: interval)
                results.append(engine.result(for: day, evidence: evidence, rules: rules,
                                             codes: codes, corrections: corrections))
            }
            return results
        }.value
    }

    /// Calculates results for `start...end`, inclusive, from the store off the main thread.
    public func results(from start: DayKey, through end: DayKey) async throws -> [DayResult] {
        guard start <= end else { return [] }
        var days: [DayKey] = []
        var current = start
        while current <= end {
            days.append(current)
            guard let interval = current.interval(calendar: calendar),
                  let nextDate = calendar.date(byAdding: .day, value: 1, to: interval.start) else { break }
            let next = DayKey(nextDate, calendar: calendar)
            guard next > current else { break }
            current = next
        }
        return try await calculate(days: days)
    }

    /// The corrections in a day's interval.
    public func corrections(in day: DayKey) async throws -> [Correction] {
        guard let interval = day.interval(calendar: calendar) else { return [] }
        return try await store.corrections(in: interval)
    }

    /// Saves and deletes corrections in a plan, then recalculates.
    public func applyCorrectionPlan(_ plan: CorrectionPlan) async throws {
        guard !plan.isEmpty else { return }
        for correction in plan.save {
            try await store.save(correction)
        }
        for id in plan.delete {
            try await store.deleteCorrection(id)
        }
        await refresh()
    }
}
