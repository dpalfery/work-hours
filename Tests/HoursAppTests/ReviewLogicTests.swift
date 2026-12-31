import Foundation
import HoursCore
import HoursStore
import XCTest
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

final class ReviewLogicTests: XCTestCase {
    func testDayStateAndAssignedTotal() {
        let assigned = reviewAllocation(reviewDate(9), reviewDate(10), code: "ORCH",
                                        confidence: .medium)
        let review = reviewAllocation(reviewDate(10), reviewDate(11), code: nil, status: .review,
                                      confidence: .low)
        let ignored = reviewAllocation(reviewDate(11), reviewDate(12), code: nil, status: .ignored,
                                       confidence: .low, decidedBy: "Outside working hours")
        let ready = DayResult(day: DayKey("2026-12-22"), allocations: [assigned, ignored])
        let summary = ReviewDaySummary(result: ready)
        XCTAssertEqual(summary.total, 3600)
        XCTAssertEqual(summary.state, .ready)
        XCTAssertEqual(summary.state.label, "Ready")

        let needs = DayResult(day: DayKey("2026-12-21"), allocations: [assigned, review])
        XCTAssertEqual(ReviewSummaries.state(for: needs), .needsReview)
        XCTAssertEqual(ReviewSummaries.assignedTotal(for: needs), 3600)

        let confirmed = DayResult(day: DayKey("2026-12-20"), allocations: [review],
                                  confirmedAt: reviewDate(12))
        XCTAssertEqual(ReviewSummaries.state(for: confirmed), .confirmed)
        XCTAssertEqual(ReviewDayState.needsReview.label, "Needs review")
        XCTAssertEqual(ReviewDayState.confirmed.label, "Confirmed")

        let summaries = ReviewSummaries.summaries(from: [ready, needs, confirmed])
        XCTAssertEqual(summaries.map(\.day), [DayKey("2026-12-22"), DayKey("2026-12-21"), DayKey("2026-12-20")])
    }

    func testCodeTotalsWithConfidenceBreakdown() {
        let result = DayResult(day: DayKey("2026-12-22"), allocations: [
            reviewAllocation(reviewDate(9), reviewDate(10), code: "ORCH", confidence: .high),
            reviewAllocation(reviewDate(10), reviewDate(10, 30), code: "ORCH", confidence: .medium),
            reviewAllocation(reviewDate(10, 30), reviewDate(10, 45), code: "ORCH", confidence: .low),
            reviewAllocation(reviewDate(11), reviewDate(12), code: "ELM", confidence: .high),
            reviewAllocation(reviewDate(12), reviewDate(13), code: nil, status: .review),
            reviewAllocation(reviewDate(13), reviewDate(14), code: nil, status: .ignored),
        ])
        let totals = ReviewTotals.byCode(for: result, codeOrder: ["ELM", "ORCH"])
        XCTAssertEqual(totals.map(\.code), ["ELM", "ORCH"])
        let ORCH = totals[1]
        XCTAssertEqual(ORCH.total, 6300)
        XCTAssertEqual(ORCH.high, 3600)
        XCTAssertEqual(ORCH.medium, 1800)
        XCTAssertEqual(ORCH.low, 900)
        XCTAssertEqual(ORCH.seconds(for: .medium), 1800)
        let ELM = totals[0]
        XCTAssertEqual(ELM.total, 3600)
        XCTAssertEqual(ELM.high, 3600)
        XCTAssertEqual(ELM.medium, 0)
        XCTAssertEqual(ELM.low, 0)
    }

    func testTimelineHidesNotCountedUnlessAsked() {
        let assigned = reviewAllocation(reviewDate(9), reviewDate(10), code: "ORCH",
                                        decidedBy: "Paper-boat daytime")
        let outside = reviewAllocation(reviewDate(19), reviewDate(20), code: nil, status: .ignored,
                                       confidence: .low, decidedBy: "Outside working hours")
        let added = reviewAllocation(reviewDate(11), reviewDate(11, 30), code: "ELM",
                                     project: nil, decidedBy: "Added by you")
        let result = DayResult(day: DayKey("2026-12-22"), allocations: [outside, added, assigned])
        let hidden = ReviewTimeline.visibleAllocations(for: result, showNotCounted: false)
        XCTAssertEqual(hidden.map(\.decidedBy), ["Paper-boat daytime", "Added by you"])
        let shown = ReviewTimeline.visibleAllocations(for: result, showNotCounted: true)
        XCTAssertEqual(shown.map(\.decidedBy), ["Paper-boat daytime", "Added by you", "Outside working hours"])
        XCTAssertTrue(ReviewTimeline.isNotCounted(outside))
        XCTAssertFalse(ReviewTimeline.isNotCounted(assigned))
        XCTAssertEqual(ReviewTimeline.whyText(for: assigned), "Paper-boat daytime · Call")
        XCTAssertEqual(ReviewTimeline.codeText(for: assigned), "ORCH")
        XCTAssertEqual(ReviewTimeline.codeText(for: outside), "Not counted")
        let review = reviewAllocation(reviewDate(12), reviewDate(13), code: nil, status: .review)
        XCTAssertEqual(ReviewTimeline.codeText(for: review), "Review")
    }

    func testEvidenceShowsLocalDetailOrOtherMac() {
        let local = Evidence(id: "a", kind: .commit, start: reviewDate(9), project: "ORCH",
                             machine: "My Mac", localDetail: "Design doc")
        let other = Evidence(id: "b", kind: .commit, start: reviewDate(10), project: "ORCH",
                             machine: "Work Mac", localDetail: nil)
        let same = Evidence(id: "c", kind: .prompt, start: reviewDate(11), project: "ORCH",
                            machine: "My Mac", localDetail: nil)
        let elsewhere = Evidence(id: "d", kind: .commit, start: reviewDate(12), project: "ORCH",
                                 machine: Evidence.elsewhere, localDetail: nil)
        XCTAssertEqual(EvidenceLines.detailText(for: local, currentMachine: "My Mac"), "Design doc")
        XCTAssertEqual(EvidenceLines.detailText(for: other, currentMachine: "My Mac"), "Seen on Work Mac")
        XCTAssertEqual(EvidenceLines.detailText(for: same, currentMachine: "My Mac"), "Seen on this Mac")
        XCTAssertEqual(EvidenceLines.detailText(for: elsewhere, currentMachine: "My Mac"), "Seen on another Mac")
        let items = EvidenceLines.items(for: [local, other], currentMachine: "My Mac")
        XCTAssertEqual(items.map(\.detail), ["Design doc", "Seen on Work Mac"])
        XCTAssertEqual(items.map(\.hasLocalDetail), [true, false])
        XCTAssertEqual(EvidenceLines.kindLabel(.commit), "Commit")
    }

    func testCorrectionMathChangeMarkAndSplit() throws {
        let start = reviewDate(9)
        let end = reviewDate(11)
        let changed = try XCTUnwrap(CorrectionMath.changeCode(start: start, end: end, code: "ORCH"))
        XCTAssertEqual(changed.start, start)
        XCTAssertEqual(changed.end, end)
        XCTAssertEqual(changed.code, "ORCH")
        XCTAssertNil(CorrectionMath.changeCode(start: start, end: end, code: "  "))
        XCTAssertNil(CorrectionMath.changeCode(start: end, end: start, code: "ORCH"))

        let notWork = try XCTUnwrap(CorrectionMath.markNotWork(start: start, end: end))
        XCTAssertNil(notWork.code)
        XCTAssertNil(CorrectionMath.markNotWork(start: end, end: start))

        let splitAt = reviewDate(10)
        let pair = try XCTUnwrap(CorrectionMath.split(start: start, end: end, at: splitAt,
                                                      leftCode: "ORCH", rightCode: "ELM"))
        XCTAssertEqual(pair.left.start, start)
        XCTAssertEqual(pair.left.end, splitAt)
        XCTAssertEqual(pair.left.code, "ORCH")
        XCTAssertEqual(pair.right.start, splitAt)
        XCTAssertEqual(pair.right.end, end)
        XCTAssertEqual(pair.right.code, "ELM")
        XCTAssertEqual(pair.left.end.timeIntervalSince(pair.left.start)
                       + pair.right.end.timeIntervalSince(pair.right.start),
                       end.timeIntervalSince(start))
        XCTAssertNil(CorrectionMath.split(start: start, end: end, at: start, leftCode: "A", rightCode: "B"))
        XCTAssertNil(CorrectionMath.split(start: start, end: end, at: end, leftCode: "A", rightCode: "B"))
        XCTAssertNil(CorrectionMath.split(start: start, end: end, at: reviewDate(8), leftCode: "A", rightCode: "B"))
    }

    func testAddedTimeValidation() {
        let day = DayKey("2026-12-22")
        let existing = [reviewAllocation(reviewDate(9), reviewDate(10), code: "ORCH")]
        XCTAssertNil(CorrectionMath.addedTimeProblem(start: reviewDate(10), end: reviewDate(11), day: day,
                                                     existing: existing, calendar: utcCalendar()))
        XCTAssertEqual(CorrectionMath.addedTimeProblem(start: reviewDate(9, 30), end: reviewDate(10, 30),
                                                       day: day, existing: existing, calendar: utcCalendar()),
                       "Time overlaps another piece")
        XCTAssertEqual(CorrectionMath.addedTimeProblem(start: reviewDate(11), end: reviewDate(11),
                                                       day: day, existing: existing, calendar: utcCalendar()),
                       "End must be after start")
        let priorDay = utcDate(2026, 12, 21, 23, 0, calendar: utcCalendar())
        XCTAssertEqual(CorrectionMath.addedTimeProblem(start: priorDay, end: reviewDate(1), day: day,
                                                       existing: existing, calendar: utcCalendar()),
                       "Time must be on this day")
        XCTAssertEqual(CorrectionMath.defaultTime(on: day, hour: 14, minute: 30, calendar: utcCalendar()),
                       reviewDate(14, 30))
    }

    func testCorrectionPlannerReplacesWithoutLosingOtherPieces() throws {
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
        XCTAssertEqual(splitPlan.save.count, 4)
        XCTAssertTrue(splitPlan.delete.isEmpty)
        XCTAssertTrue(splitPlan.save.contains { $0.id == oldID && $0.start == start && $0.end == middle && $0.code == "ORCH" })
        XCTAssertTrue(splitPlan.save.contains { $0.id == biggerID && $0.start == reviewDate(8) && $0.end == start })
        XCTAssertTrue(splitPlan.save.contains { $0.start == end && $0.end == reviewDate(12) && $0.code == "ORCH" })
        XCTAssertTrue(splitPlan.save.contains { $0.start == middle && $0.end == end && $0.code == "ELM" })

        // Changing exact code reuses the same id in one save.
        let exact = CorrectionPlanner.replace(
            interval: DateInterval(start: start, end: end),
            pieces: [CorrectionPiece(start: start, end: end, code: "ELM")],
            existing: [old]
        )
        XCTAssertEqual(exact.save.count, 1)
        XCTAssertEqual(exact.save.first?.id, oldID)
        XCTAssertEqual(exact.save.first?.code, "ELM")
        XCTAssertTrue(exact.delete.isEmpty)

        // Undo after exact change restores the old correction under the same id.
        let undo = CorrectionPlanner.undo(previous: [old], plan: exact)
        XCTAssertEqual(undo.save, [old])
        XCTAssertTrue(undo.delete.isEmpty)

        // Undo after split removes the new id and restores both originals.
        let splitUndo = CorrectionPlanner.undo(previous: [old, bigger], plan: splitPlan)
        XCTAssertTrue(splitUndo.save.contains(old))
        XCTAssertTrue(splitUndo.save.contains(bigger))
        XCTAssertEqual(Set(splitUndo.delete), Set(splitPlan.save.map(\.id)).subtracting([oldID, biggerID]))
    }

    func testCorrectionPlannerRemovesAndRestoresOverlapping() {
        let oldID = UUID()
        let old = Correction(id: oldID, start: reviewDate(9), end: reviewDate(11), code: "ORCH")
        let remove = CorrectionPlanner.replace(interval: DateInterval(start: reviewDate(9), end: reviewDate(11)),
                                               pieces: [], existing: [old])
        XCTAssertTrue(remove.save.isEmpty)
        XCTAssertEqual(remove.delete, [oldID])
        let undo = CorrectionPlanner.undo(previous: [old], plan: remove)
        XCTAssertEqual(undo.save, [old])
        XCTAssertTrue(undo.delete.isEmpty)
    }

    @MainActor
    func testReviewModelChangeCodeTwiceAndUndo() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: utcCalendar())
        let rig = try await TestRig(readers: [], now: now)
        defer { rig.cleanup() }
        let day = DayKey("2026-12-22")
        let interval = try XCTUnwrap(day.interval(calendar: utcCalendar()))
        let evidence = Evidence(id: "c1", kind: .commit, start: reviewDate(10), project: "ORCH",
                                machine: "TestMac")
        try await rig.store.replaceEvidence([evidence], kinds: [.commit], in: interval)
        await rig.model.refresh()
        let controller = ReviewScreenModel(model: rig.model)
        controller.select(day)
        let original = try XCTUnwrap(controller.selectedResult?.allocations.first)
        XCTAssertEqual(original.code, "ORCH")

        await controller.changeCode(of: original, to: "PRESALES")
        let afterFirst = try XCTUnwrap(controller.selectedResult?.allocations.first)
        XCTAssertEqual(afterFirst.code, "PRESALES")
        XCTAssertEqual(afterFirst.decidedBy, "Corrected by you")
        let firstCount = try await rig.model.corrections(in: day).count
        XCTAssertEqual(firstCount, 1)
        XCTAssertEqual(controller.alwaysRuleProject, "ORCH")
        XCTAssertEqual(controller.alwaysRuleCode, "PRESALES")
        XCTAssertEqual(controller.alwaysRuleSuggestion?.projects, ["ORCH"])
        XCTAssertEqual(controller.alwaysRuleSuggestion?.steps.map(\.code), ["PRESALES"])

        // Changing back to a code that sorts lower must still win.
        await controller.changeCode(of: afterFirst, to: "ORCH")
        let afterSecond = try XCTUnwrap(controller.selectedResult?.allocations.first)
        XCTAssertEqual(afterSecond.code, "ORCH")
        let secondCorrections = try await rig.model.corrections(in: day)
        XCTAssertEqual(secondCorrections.count, 1)

        await controller.undo()
        XCTAssertEqual(controller.selectedResult?.allocations.first?.code, "PRESALES")
        await controller.undo()
        XCTAssertEqual(controller.selectedResult?.allocations.first?.code, "ORCH")
        XCTAssertEqual(controller.selectedResult?.allocations.first?.decidedBy, "Default for ORCH")
        let remaining = try await rig.model.corrections(in: day)
        XCTAssertTrue(remaining.isEmpty)
        XCTAssertFalse(controller.canUndo)
    }

    @MainActor
    func testReviewModelAddTimeIsAddedAndOverlapRejected() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: utcCalendar())
        let rig = try await TestRig(readers: [], now: now)
        defer { rig.cleanup() }
        let day = DayKey("2026-12-22")
        let controller = ReviewScreenModel(model: rig.model)
        await rig.model.refresh()
        controller.select(day)
        await controller.addTime(start: reviewDate(9), end: reviewDate(10, 30), code: "ELM")
        let added = try XCTUnwrap(controller.selectedResult?.allocations.first)
        XCTAssertEqual(added.code, "ELM")
        XCTAssertNil(added.project)
        XCTAssertEqual(added.confidence, .high)
        XCTAssertEqual(added.decidedBy, "Added by you")
        XCTAssertEqual(controller.selectedResult?.totals["ELM"], 5400)

        await controller.addTime(start: reviewDate(10), end: reviewDate(11), code: "ORCH")
        XCTAssertEqual(controller.errorMessage, "Time overlaps another piece")
        XCTAssertEqual(controller.selectedResult?.totals["ORCH"], nil)
    }

    @MainActor
    func testCalculateAnyRangeOffWindow() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: utcCalendar())
        let rig = try await TestRig(readers: [], now: now, windowDays: 1)
        defer { rig.cleanup() }
        let older = DayKey("2026-12-10")
        let interval = try XCTUnwrap(older.interval(calendar: utcCalendar()))
        let event = utcDate(2026, 12, 10, 10, 0, calendar: utcCalendar())
        let evidence = Evidence(id: "old1", kind: .commit, start: event, project: "ORCH",
                                machine: "TestMac")
        try await rig.store.replaceEvidence([evidence], kinds: [.commit], in: interval)
        await rig.model.refresh()
        XCTAssertNil(rig.model.result(for: older))
        XCTAssertEqual(rig.model.results.count, 1)

        let loaded = try await rig.model.results(from: DayKey("2026-12-09"), through: DayKey("2026-12-11"))
        XCTAssertEqual(loaded.map(\.day), [DayKey("2026-12-09"), DayKey("2026-12-10"), DayKey("2026-12-11")])
        XCTAssertGreaterThan(loaded[1].totals["ORCH"] ?? 0, 0)
        XCTAssertEqual(rig.model.results.count, 1)
    }

    @MainActor
    func testConfirmAndReopenOlderDayOutsideWindow() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: utcCalendar())
        let rig = try await TestRig(readers: [], now: now, windowDays: 1)
        defer { rig.cleanup() }
        let older = DayKey("2026-12-10")
        let interval = try XCTUnwrap(older.interval(calendar: utcCalendar()))
        let event = utcDate(2026, 12, 10, 10, 0, calendar: utcCalendar())
        try await rig.store.replaceEvidence([
            Evidence(id: "old1", kind: .commit, start: event, project: "ORCH", machine: "TestMac"),
        ], kinds: [.commit], in: interval)
        await rig.model.refresh()
        let controller = ReviewScreenModel(model: rig.model)
        controller.select(older)
        await controller.loadSelectedIfNeeded()
        XCTAssertGreaterThan(controller.selectedResult?.totals["ORCH"] ?? 0, 0)
        XCTAssertNil(controller.selectedResult?.confirmedAt)

        let piece = try XCTUnwrap(controller.selectedResult?.allocations.first)
        await controller.changeCode(of: piece, to: "ELM")
        XCTAssertGreaterThan(controller.selectedResult?.totals["ELM"] ?? 0, 0)
        await controller.undo()
        XCTAssertNil(controller.selectedResult?.totals["ELM"])

        await controller.confirmSelectedDay()
        XCTAssertNotNil(controller.selectedResult?.confirmedAt)
        let stored = try await rig.store.confirmed(older)
        XCTAssertNotNil(stored)

        await controller.reopenSelectedDay()
        XCTAssertNil(controller.selectedResult?.confirmedAt)
        let after = try await rig.store.confirmed(older)
        XCTAssertNil(after)
    }
}
