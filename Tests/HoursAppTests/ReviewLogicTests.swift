import Foundation
import HoursCore
import HoursStore
import Testing
@testable import HoursApp

private func reviewDate(_ hour: Int, _ minute: Int = 0, day: Int = 22) -> Date {
    utcDate(2026, 12, day, hour, minute, calendar: utcCalendar())
}

private func reviewAllocation(_ start: Date, _ end: Date, code: String?, status: Allocation.Status = .assigned,
                              project: String? = "ORCH", confidence: Confidence = .high,
                              decidedBy: String = "Rule") -> Allocation {
    Allocation(start: start, end: end, project: project, code: code, status: status,
               confidence: confidence, decidedBy: decidedBy, reason: "Call", evidenceIDs: [])
}

final class ReviewLogicTests {
    @Test func testDayStateAndAssignedTotal() {
        let assigned = reviewAllocation(reviewDate(9), reviewDate(10), code: "ORCH",
                                        confidence: .medium)
        let review = reviewAllocation(reviewDate(10), reviewDate(11), code: nil, status: .review,
                                      confidence: .low)
        let ignored = reviewAllocation(reviewDate(11), reviewDate(12), code: nil, status: .ignored,
                                       confidence: .low, decidedBy: "Outside working hours")
        let ready = DayResult(day: DayKey("2026-12-22"), allocations: [assigned, ignored])
        let summary = ReviewDaySummary(result: ready)
        #expect(summary.total == 3600)
        #expect(summary.state == .ready)
        #expect(summary.state.label == "Ready")

        let needs = DayResult(day: DayKey("2026-12-21"), allocations: [assigned, review])
        #expect(ReviewSummaries.state(for: needs) == .needsReview)
        #expect(ReviewSummaries.assignedTotal(for: needs) == 3600)

        let confirmed = DayResult(day: DayKey("2026-12-20"), allocations: [review],
                                  confirmedAt: reviewDate(12))
        #expect(ReviewSummaries.state(for: confirmed) == .confirmed)
        #expect(ReviewDayState.needsReview.label == "Needs review")
        #expect(ReviewDayState.confirmed.label == "Confirmed")

        let summaries = ReviewSummaries.summaries(from: [ready, needs, confirmed])
        #expect(summaries.map(\.day) == [DayKey("2026-12-22"), DayKey("2026-12-21"), DayKey("2026-12-20")])
    }

    @Test func testCodeTotalsWithConfidenceBreakdown() {
        let result = DayResult(day: DayKey("2026-12-22"), allocations: [
            reviewAllocation(reviewDate(9), reviewDate(10), code: "ORCH", confidence: .high),
            reviewAllocation(reviewDate(10), reviewDate(10, 30), code: "ORCH", confidence: .medium),
            reviewAllocation(reviewDate(10, 30), reviewDate(10, 45), code: "ORCH", confidence: .low),
            reviewAllocation(reviewDate(11), reviewDate(12), code: "ELM", confidence: .high),
            reviewAllocation(reviewDate(12), reviewDate(13), code: nil, status: .review),
            reviewAllocation(reviewDate(13), reviewDate(14), code: nil, status: .ignored),
        ])
        let totals = ReviewTotals.byCode(for: result, codeOrder: ["ELM", "ORCH"])
        #expect(totals.map(\.code) == ["ELM", "ORCH"])
        let ORCH = totals[1]
        #expect(ORCH.total == 6300)
        #expect(ORCH.high == 3600)
        #expect(ORCH.medium == 1800)
        #expect(ORCH.low == 900)
        #expect(ORCH.seconds(for: .medium) == 1800)
        let ELM = totals[0]
        #expect(ELM.total == 3600)
        #expect(ELM.high == 3600)
        #expect(ELM.medium == 0)
        #expect(ELM.low == 0)
    }

    @Test func testTimelineHidesNotCountedUnlessAsked() {
        let assigned = reviewAllocation(reviewDate(9), reviewDate(10), code: "ORCH",
                                        decidedBy: "Paper-boat daytime")
        let outside = reviewAllocation(reviewDate(19), reviewDate(20), code: nil, status: .ignored,
                                       confidence: .low, decidedBy: "Outside working hours")
        let added = reviewAllocation(reviewDate(11), reviewDate(11, 30), code: "ELM",
                                     project: nil, decidedBy: "Added by you")
        let result = DayResult(day: DayKey("2026-12-22"), allocations: [outside, added, assigned])
        let hidden = ReviewTimeline.visibleAllocations(for: result, showNotCounted: false)
        #expect(hidden.map(\.decidedBy) == ["Paper-boat daytime", "Added by you"])
        let shown = ReviewTimeline.visibleAllocations(for: result, showNotCounted: true)
        #expect(shown.map(\.decidedBy) == ["Paper-boat daytime", "Added by you", "Outside working hours"])
        #expect(ReviewTimeline.isNotCounted(outside))
        #expect(!(ReviewTimeline.isNotCounted(assigned)))
        #expect(ReviewTimeline.whyText(for: assigned) == "Paper-boat daytime · Call")
        #expect(ReviewTimeline.codeText(for: assigned) == "ORCH")
        #expect(ReviewTimeline.codeText(for: outside) == "Not counted")
        let review = reviewAllocation(reviewDate(12), reviewDate(13), code: nil, status: .review)
        #expect(ReviewTimeline.codeText(for: review) == "Review")
    }

    @Test func testEvidenceShowsLocalDetailOrOtherMac() {
        let local = Evidence(id: "a", kind: .commit, start: reviewDate(9), project: "ORCH",
                             machine: "My Mac", localDetail: "Design doc")
        let other = Evidence(id: "b", kind: .commit, start: reviewDate(10), project: "ORCH",
                             machine: "Work Mac", localDetail: nil)
        let same = Evidence(id: "c", kind: .prompt, start: reviewDate(11), project: "ORCH",
                            machine: "My Mac", localDetail: nil)
        let elsewhere = Evidence(id: "d", kind: .commit, start: reviewDate(12), project: "ORCH",
                                 machine: Evidence.elsewhere, localDetail: nil)
        #expect(EvidenceLines.detailText(for: local, currentMachine: "My Mac") == "Design doc")
        #expect(EvidenceLines.detailText(for: other, currentMachine: "My Mac") == "Seen on Work Mac")
        #expect(EvidenceLines.detailText(for: same, currentMachine: "My Mac") == "Seen on this Mac")
        #expect(EvidenceLines.detailText(for: elsewhere, currentMachine: "My Mac") == "Seen on another Mac")
        let items = EvidenceLines.items(for: [local, other], currentMachine: "My Mac")
        #expect(items.map(\.detail) == ["Design doc", "Seen on Work Mac"])
        #expect(items.map(\.hasLocalDetail) == [true, false])
        #expect(EvidenceLines.kindLabel(.commit) == "Commit")
    }

    @Test func testCorrectionMathChangeMarkAndSplit() throws {
        let start = reviewDate(9)
        let end = reviewDate(11)
        let changed = try #require(CorrectionMath.changeCode(start: start, end: end, code: "ORCH"))
        #expect(changed.start == start)
        #expect(changed.end == end)
        #expect(changed.code == "ORCH")
        #expect(CorrectionMath.changeCode(start: start, end: end, code: "  ") == nil)
        #expect(CorrectionMath.changeCode(start: end, end: start, code: "ORCH") == nil)

        let notWork = try #require(CorrectionMath.markNotWork(start: start, end: end))
        #expect(notWork.code == nil)
        #expect(CorrectionMath.markNotWork(start: end, end: start) == nil)

        let splitAt = reviewDate(10)
        let pair = try #require(CorrectionMath.split(start: start, end: end, at: splitAt,
                                                      leftCode: "ORCH", rightCode: "ELM"))
        #expect(pair.left.start == start)
        #expect(pair.left.end == splitAt)
        #expect(pair.left.code == "ORCH")
        #expect(pair.right.start == splitAt)
        #expect(pair.right.end == end)
        #expect(pair.right.code == "ELM")
        #expect(pair.left.end.timeIntervalSince(pair.left.start)
                       + pair.right.end.timeIntervalSince(pair.right.start) == end.timeIntervalSince(start))
        #expect(CorrectionMath.split(start: start, end: end, at: start, leftCode: "A", rightCode: "B") == nil)
        #expect(CorrectionMath.split(start: start, end: end, at: end, leftCode: "A", rightCode: "B") == nil)
        #expect(CorrectionMath.split(start: start, end: end, at: reviewDate(8), leftCode: "A", rightCode: "B") == nil)
    }

    @Test func testAddedTimeValidation() {
        let day = DayKey("2026-12-22")
        let existing = [reviewAllocation(reviewDate(9), reviewDate(10), code: "ORCH")]
        #expect(CorrectionMath.addedTimeProblem(start: reviewDate(10), end: reviewDate(11), day: day,
                                                     existing: existing, calendar: utcCalendar()) == nil)
        #expect(CorrectionMath.addedTimeProblem(start: reviewDate(9, 30), end: reviewDate(10, 30),
                                                       day: day, existing: existing, calendar: utcCalendar()) == "Time overlaps another piece")
        #expect(CorrectionMath.addedTimeProblem(start: reviewDate(11), end: reviewDate(11),
                                                       day: day, existing: existing, calendar: utcCalendar()) == "End must be after start")
        let priorDay = utcDate(2026, 12, 21, 23, 0, calendar: utcCalendar())
        #expect(CorrectionMath.addedTimeProblem(start: priorDay, end: reviewDate(1), day: day,
                                                       existing: existing, calendar: utcCalendar()) == "Time must be on this day")
        #expect(CorrectionMath.defaultTime(on: day, hour: 14, minute: 30, calendar: utcCalendar()) == reviewDate(14, 30))
    }

    @Test func testCorrectionPlannerReplacesWithoutLosingOtherPieces() throws {
        let start = reviewDate(9)
        let end = reviewDate(11)
        let middle = reviewDate(10)
        let oldID = UUID(uuidString: "11111111-1111-4111-8111-111111111111")!
        let biggerID = UUID(uuidString: "22222222-2222-4222-8222-222222222222")!
        let bigger = Correction(id: biggerID, start: reviewDate(8), end: reviewDate(12), code: "ORCH")
        let old = Correction(id: oldID, start: start, end: end, code: "ORCH")

        // Split the old correction in two: reuses old ID and adds one new correction.
        let splitPlan = CorrectionPlanner.replace(
            interval: DateInterval(start: start, end: end),
            pieces: [CorrectionPiece(start: start, end: middle, code: "ORCH"),
                     CorrectionPiece(start: middle, end: end, code: "ELM")],
            existing: [old, bigger]
        )
        #expect(splitPlan.save.count == 4)
        #expect(splitPlan.delete.isEmpty)
        #expect(splitPlan.save.contains { $0.id == oldID && $0.start == start && $0.end == middle && $0.code == "ORCH" })
        #expect(splitPlan.save.contains { $0.id == biggerID && $0.start == reviewDate(8) && $0.end == start })
        #expect(splitPlan.save.contains { $0.start == end && $0.end == reviewDate(12) && $0.code == "ORCH" })
        #expect(splitPlan.save.contains { $0.start == middle && $0.end == end && $0.code == "ELM" })

        // Changing exact code reuses the same id in one save.
        let exact = CorrectionPlanner.replace(
            interval: DateInterval(start: start, end: end),
            pieces: [CorrectionPiece(start: start, end: end, code: "ELM")],
            existing: [old]
        )
        #expect(exact.save.count == 1)
        #expect(exact.save.first?.id == oldID)
        #expect(exact.save.first?.code == "ELM")
        #expect(exact.delete.isEmpty)

        // Undo after exact change restores the old correction under the same id.
        let undo = CorrectionPlanner.undo(previous: [old], plan: exact)
        #expect(undo.save == [old])
        #expect(undo.delete.isEmpty)

        // Undo after split removes the new id and restores both originals.
        let splitUndo = CorrectionPlanner.undo(previous: [old, bigger], plan: splitPlan)
        #expect(splitUndo.save.contains(old))
        #expect(splitUndo.save.contains(bigger))
        #expect(Set(splitUndo.delete) == Set(splitPlan.save.map(\.id)).subtracting([oldID, biggerID]))
    }

    @Test func testCorrectionPlannerRemovesAndRestoresOverlapping() {
        let oldID = UUID()
        let old = Correction(id: oldID, start: reviewDate(9), end: reviewDate(11), code: "ORCH")
        let remove = CorrectionPlanner.replace(interval: DateInterval(start: reviewDate(9), end: reviewDate(11)),
                                               pieces: [], existing: [old])
        #expect(remove.save.isEmpty)
        #expect(remove.delete == [oldID])
        let undo = CorrectionPlanner.undo(previous: [old], plan: remove)
        #expect(undo.save == [old])
        #expect(undo.delete.isEmpty)
    }

    @MainActor
    @Test func testReviewModelChangeCodeTwiceAndUndo() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: utcCalendar())
        let rig = try await TestRig(readers: [], now: now)
        defer { rig.cleanup() }
        let day = DayKey("2026-12-22")
        let interval = try #require(day.interval(calendar: utcCalendar()))
        let evidence = Evidence(id: "c1", kind: .commit, start: reviewDate(10), project: "ORCH",
                                machine: "TestMac")
        try await rig.store.replaceEvidence([evidence], kinds: [.commit], in: interval)
        await rig.model.refresh()
        let controller = ReviewScreenModel(model: rig.model)
        controller.select(day)
        let original = try #require(controller.selectedResult?.allocations.first)
        #expect(original.code == "ORCH")

        await controller.changeCode(of: original, to: "PRESALES")
        let afterFirst = try #require(controller.selectedResult?.allocations.first)
        #expect(afterFirst.code == "PRESALES")
        #expect(afterFirst.decidedBy == "Corrected by you")
        let firstCount = try await rig.model.corrections(in: day).count
        #expect(firstCount == 1)
        #expect(controller.alwaysRuleProject == "ORCH")
        #expect(controller.alwaysRuleCode == "PRESALES")
        #expect(controller.alwaysRuleSuggestion?.projects == ["ORCH"])
        #expect(controller.alwaysRuleSuggestion?.steps.map(\.code) == ["PRESALES"])

        // Changing back to a code that sorts lower must still win.
        await controller.changeCode(of: afterFirst, to: "ORCH")
        let afterSecond = try #require(controller.selectedResult?.allocations.first)
        #expect(afterSecond.code == "ORCH")
        let secondCorrections = try await rig.model.corrections(in: day)
        #expect(secondCorrections.count == 1)

        await controller.undo()
        #expect(controller.selectedResult?.allocations.first?.code == "PRESALES")
        await controller.undo()
        #expect(controller.selectedResult?.allocations.first?.code == "ORCH")
        #expect(controller.selectedResult?.allocations.first?.decidedBy == "Default for ORCH")
        let remaining = try await rig.model.corrections(in: day)
        #expect(remaining.isEmpty)
        #expect(!(controller.canUndo))
    }

    @MainActor
    @Test func testReviewModelAddTimeIsAddedAndOverlapRejected() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: utcCalendar())
        let rig = try await TestRig(readers: [], now: now)
        defer { rig.cleanup() }
        let day = DayKey("2026-12-22")
        let controller = ReviewScreenModel(model: rig.model)
        await rig.model.refresh()
        controller.select(day)
        await controller.addTime(start: reviewDate(9), end: reviewDate(10, 30), code: "ELM")
        let added = try #require(controller.selectedResult?.allocations.first)
        #expect(added.code == "ELM")
        #expect(added.project == nil)
        #expect(added.confidence == .high)
        #expect(added.decidedBy == "Added by you")
        #expect(controller.selectedResult?.totals["ELM"] == 5400)

        await controller.addTime(start: reviewDate(10), end: reviewDate(11), code: "ORCH")
        #expect(controller.errorMessage == "Time overlaps another piece")
        #expect(controller.selectedResult?.totals["ORCH"] == nil)
    }

    @MainActor
    @Test func testCalculateAnyRangeOffWindow() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: utcCalendar())
        let rig = try await TestRig(readers: [], now: now, windowDays: 1)
        defer { rig.cleanup() }
        let older = DayKey("2026-12-10")
        let interval = try #require(older.interval(calendar: utcCalendar()))
        let event = utcDate(2026, 12, 10, 10, 0, calendar: utcCalendar())
        let evidence = Evidence(id: "old1", kind: .commit, start: event, project: "ORCH",
                                machine: "TestMac")
        try await rig.store.replaceEvidence([evidence], kinds: [.commit], in: interval)
        await rig.model.refresh()
        #expect(rig.model.result(for: older) == nil)
        #expect(rig.model.results.count == 1)

        let loaded = try await rig.model.results(from: DayKey("2026-12-09"), through: DayKey("2026-12-11"))
        #expect(loaded.map(\.day) == [DayKey("2026-12-09"), DayKey("2026-12-10"), DayKey("2026-12-11")])
        #expect(loaded[1].totals["ORCH"] ?? 0 > 0)
        #expect(rig.model.results.count == 1)
    }

    @MainActor
    @Test func testConfirmAndReopenOlderDayOutsideWindow() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: utcCalendar())
        let rig = try await TestRig(readers: [], now: now, windowDays: 1)
        defer { rig.cleanup() }
        let older = DayKey("2026-12-10")
        let interval = try #require(older.interval(calendar: utcCalendar()))
        let event = utcDate(2026, 12, 10, 10, 0, calendar: utcCalendar())
        try await rig.store.replaceEvidence([
            Evidence(id: "old1", kind: .commit, start: event, project: "ORCH", machine: "TestMac"),
        ], kinds: [.commit], in: interval)
        await rig.model.refresh()
        let controller = ReviewScreenModel(model: rig.model)
        controller.select(older)
        await controller.loadSelectedIfNeeded()
        #expect(controller.selectedResult?.totals["ORCH"] ?? 0 > 0)
        #expect(controller.selectedResult?.confirmedAt == nil)

        let piece = try #require(controller.selectedResult?.allocations.first)
        await controller.changeCode(of: piece, to: "ELM")
        #expect(controller.selectedResult?.totals["ELM"] ?? 0 > 0)
        await controller.undo()
        #expect(controller.selectedResult?.totals["ELM"] == nil)

        await controller.confirmSelectedDay()
        #expect(controller.selectedResult?.confirmedAt != nil)
        let stored = try await rig.store.confirmed(older)
        #expect(stored != nil)

        await controller.reopenSelectedDay()
        #expect(controller.selectedResult?.confirmedAt == nil)
        let after = try await rig.store.confirmed(older)
        #expect(after == nil)
    }
}
