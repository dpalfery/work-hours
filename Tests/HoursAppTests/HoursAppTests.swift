import Foundation
import HoursCore
import HoursStore
import XCTest
@testable import HoursApp

final class AppModelTests: XCTestCase {
    private let calendar = utcCalendar()

    @MainActor
    private func makeRig(readers: [ReaderSpec], now: Date, appVersion: String = "1.0") async throws -> TestRig {
        try await TestRig(readers: readers, now: now, appVersion: appVersion)
    }

    @MainActor
    func testFailingReaderKeepsEarlierEvidence() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let event = utcDate(2026, 12, 22, 10, 0, calendar: calendar)
        let reader = FakeReader(name: "Git") { _, _ in
            ReaderResult(evidence: [Evidence(id: "c1", kind: .commit, start: event, project: "ORCH",
                                             machine: "TestMac")], note: "1 commit")
        }
        let rig = try await makeRig(readers: [ReaderSpec(reader: reader, kinds: [.commit])], now: now)
        defer { rig.cleanup() }
        await rig.model.start()

        let first = await rig.model.runNow()
        XCTAssertTrue(first)
        let day = DayKey("2026-12-22")
        let interval = try XCTUnwrap(day.interval(calendar: calendar))
        let before = try await rig.store.evidence(in: interval)
        XCTAssertEqual(before.map(\.id), ["c1"])
        XCTAssertNil(rig.model.readerStatuses.first?.error)
        XCTAssertEqual(rig.model.readerStatuses.first?.lastSuccess, now)
        XCTAssertEqual(rig.model.readerStatuses.first?.note, "1 commit")

        reader.setHandler { _, _ in throw FakeError(message: "disk went away") }
        rig.clock.advance(120)
        let second = await rig.model.runNow()
        XCTAssertTrue(second)
        let after = try await rig.store.evidence(in: interval)
        XCTAssertEqual(after.map(\.id), ["c1"])
        let status = try XCTUnwrap(rig.model.readerStatuses.first)
        XCTAssertEqual(status.error, "disk went away")
        XCTAssertEqual(status.lastSuccess, now)
        XCTAssertEqual(status.note, "1 commit")
    }

    @MainActor
    func testNotInstalledIsNotAnError() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let reader = FakeReader(name: "Claude") { _, _ in
            throw ReaderError.notInstalled("claude")
        }
        let rig = try await makeRig(readers: [ReaderSpec(reader: reader, kinds: [.prompt])], now: now)
        defer { rig.cleanup() }
        await rig.model.start()
        let ran = await rig.model.runNow()
        XCTAssertTrue(ran)
        let status = try XCTUnwrap(rig.model.readerStatuses.first)
        XCTAssertNil(status.error)
        XCTAssertEqual(status.note, "Not installed")
        XCTAssertFalse(rig.model.problems.contains { $0.contains("Claude") })
    }

    @MainActor
    func testSharedKindGroupKeepsFailedReadersEvidenceAndAddsOthers() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let time = utcDate(2026, 12, 22, 10, 0, calendar: calendar)
        let a1 = Evidence(id: "a1", kind: .prompt, start: time, project: "ORCH", machine: "TestMac")
        let a2 = Evidence(id: "a2", kind: .prompt, start: time.addingTimeInterval(60), project: "ORCH",
                          machine: "TestMac")
        let b1 = Evidence(id: "b1", kind: .prompt, start: time.addingTimeInterval(120), project: "ORCH",
                          machine: "TestMac")
        let a = FakeReader(name: "Claude") { _, _ in ReaderResult(evidence: [a1], note: "a1") }
        let b = FakeReader(name: "Codex") { _, _ in ReaderResult(evidence: [b1], note: "b1") }
        let rig = try await makeRig(readers: [
            ReaderSpec(reader: a, kinds: [.prompt, .agentActivity]),
            ReaderSpec(reader: b, kinds: [.prompt, .agentActivity]),
        ], now: now)
        defer { rig.cleanup() }
        await rig.model.start()
        let first = await rig.model.runNow()
        XCTAssertTrue(first)

        let day = DayKey("2026-12-22")
        let interval = try XCTUnwrap(day.interval(calendar: calendar))
        let initial = try await rig.store.evidence(in: interval)
        XCTAssertEqual(Set(initial.map(\.id)), ["a1", "b1"])

        a.setHandler { _, _ in ReaderResult(evidence: [a2], note: "a2") }
        b.setHandler { _, _ in throw FakeError(message: "boom") }
        rig.clock.advance(60)
        let second = await rig.model.runNow()
        XCTAssertTrue(second)

        let after = try await rig.store.evidence(in: interval)
        let ids = Set(after.map(\.id))
        XCTAssertTrue(ids.contains("b1"), "the failed reader's earlier evidence must stay")
        XCTAssertTrue(ids.contains("a2"), "the other reader's new evidence is added")
        XCTAssertTrue(ids.contains("a1"))
        let statusA = try XCTUnwrap(rig.model.readerStatuses.first { $0.name == "Claude" })
        let statusB = try XCTUnwrap(rig.model.readerStatuses.first { $0.name == "Codex" })
        XCTAssertNil(statusA.error)
        XCTAssertEqual(statusB.error, "boom")
    }

    @MainActor
    func testRunIntervalStartsAtOldestUnconfirmedDayInLastSeven() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let reader = FakeReader(name: "Git") { _, _ in ReaderResult(evidence: [], note: "none") }
        let rig = try await makeRig(readers: [ReaderSpec(reader: reader, kinds: [.commit])], now: now)
        defer { rig.cleanup() }
        rig.model.lastRun = utcDate(2026, 12, 21, 12, 0, calendar: calendar)
        await rig.model.start()
        let first = await rig.model.runNow()
        XCTAssertTrue(first)
        let firstInterval = try XCTUnwrap(reader.intervals.first)
        XCTAssertEqual(firstInterval.start, utcDate(2026, 12, 16, 0, 0, calendar: calendar))
        XCTAssertEqual(firstInterval.end, now)

        for dayText in ["2026-12-16", "2026-12-17", "2026-12-18"] {
            try await rig.model.confirm(day: DayKey(dayText))
        }
        rig.clock.advance(60)
        let second = await rig.model.runNow()
        XCTAssertTrue(second)
        let secondInterval = try XCTUnwrap(reader.intervals.last)
        XCTAssertEqual(secondInterval.start, utcDate(2026, 12, 19, 0, 0, calendar: calendar))
    }

    @MainActor
    func testFirstLaunchAndLongAbsenceReadFurtherBack() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let reader = FakeReader(name: "Git") { _, _ in ReaderResult(evidence: [], note: "none") }
        let rig = try await makeRig(readers: [ReaderSpec(reader: reader, kinds: [.commit])], now: now)
        defer { rig.cleanup() }
        await rig.model.runNow()
        rig.model.lastRun = utcDate(2026, 12, 10, 12, 0, calendar: calendar)
        await rig.model.runNow()
        XCTAssertEqual(reader.intervals.map(\.start), [utcDate(2026, 11, 21, calendar: calendar),
                                                       utcDate(2026, 12, 10, calendar: calendar)])
    }

    @MainActor
    func testReadersUseSavedProjectsAndAChangeReadsAgain() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let reader = FakeReader(name: "Git") { _, context in
            ReaderResult(evidence: [], note: context.matcher.project(in: "zebra work") ?? "none")
        }
        let rig = try await makeRig(readers: [ReaderSpec(reader: reader, kinds: [.commit])], now: now)
        defer { rig.cleanup() }
        await rig.model.tick()
        XCTAssertEqual(rig.model.readerStatuses.first?.note, "none")
        try await rig.model.saveProjects([ProjectDefinition(name: "Zebra", patterns: ["zebra"])])
        await rig.model.tick()
        for _ in 0..<200 where rig.model.isRunning || reader.callCount < 2 { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(rig.model.readerStatuses.first?.note, "Zebra")
        XCTAssertEqual(reader.intervals.last?.start, utcDate(2026, 11, 21, calendar: calendar))
    }

    @MainActor
    func testConfirmedDayStaysFixed() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let event = utcDate(2026, 12, 22, 10, 0, calendar: calendar)
        let reader = FakeReader(name: "Git") { _, _ in
            ReaderResult(evidence: [Evidence(id: "c1", kind: .commit, start: event, project: "ORCH",
                                             machine: "TestMac")], note: "1 commit")
        }
        let rig = try await makeRig(readers: [ReaderSpec(reader: reader, kinds: [.commit])], now: now)
        defer { rig.cleanup() }
        await rig.model.start()
        let ran = await rig.model.runNow()
        XCTAssertTrue(ran)

        let day = DayKey("2026-12-22")
        let calculated = try XCTUnwrap(rig.model.result(for: day))
        XCTAssertGreaterThan(calculated.totals["ORCH"] ?? 0, 0)
        XCTAssertNil(calculated.confirmedAt)

        try await rig.model.confirm(day: day)
        let confirmed = try XCTUnwrap(rig.model.result(for: day))
        XCTAssertNotNil(confirmed.confirmedAt)
        let fixed = confirmed.allocations

        let exclude = Rule(name: "No ORCH", action: .exclude, match: .init(projects: ["ORCH"]))
        try await rig.model.saveRules([exclude])
        let afterRules = try XCTUnwrap(rig.model.result(for: day))
        XCTAssertEqual(afterRules.allocations, fixed)
        XCTAssertEqual(afterRules.confirmedAt, confirmed.confirmedAt)

        rig.clock.advance(300)
        let extra = Evidence(id: "c2", kind: .commit, start: event.addingTimeInterval(1800), project: "ORCH",
                             machine: "TestMac")
        reader.setHandler { _, _ in ReaderResult(evidence: [extra], note: "more") }
        let reran = await rig.model.runNow()
        XCTAssertTrue(reran)
        let afterEvidence = try XCTUnwrap(rig.model.result(for: day))
        XCTAssertEqual(afterEvidence.allocations, fixed)
        let stored = try await rig.store.confirmed(day)
        XCTAssertEqual(stored?.allocations, fixed)

        try await rig.model.unconfirm(day: day)
        let reopened = try XCTUnwrap(rig.model.result(for: day))
        XCTAssertNil(reopened.confirmedAt)
        XCTAssertTrue(reopened.totals.isEmpty)
    }

    @MainActor
    func testRecalculatesAfterRuleChange() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let event = utcDate(2026, 12, 22, 10, 0, calendar: calendar)
        let reader = FakeReader(name: "Git") { _, _ in
            ReaderResult(evidence: [Evidence(id: "c1", kind: .commit, start: event, project: "ORCH",
                                             machine: "TestMac")], note: "1 commit")
        }
        let rig = try await makeRig(readers: [ReaderSpec(reader: reader, kinds: [.commit])], now: now)
        defer { rig.cleanup() }
        await rig.model.start()
        let ran = await rig.model.runNow()
        XCTAssertTrue(ran)
        await rig.model.waitForPendingReloads()

        let day = DayKey("2026-12-22")
        XCTAssertGreaterThan(rig.model.result(for: day)?.totals["ORCH"] ?? 0, 0)

        let exclude = Rule(name: "No ORCH", action: .exclude, match: .init(projects: ["ORCH"]))
        try await rig.model.saveRules([exclude])
        let afterExclude = rig.model.result(for: day)
        XCTAssertTrue(afterExclude?.totals.isEmpty ?? false)
        await rig.model.waitForPendingReloads()

        let assign = Rule(name: "ORCH to PRESALES", action: .assign, match: .init(projects: ["ORCH"]),
                          assign: [.init(code: "PRESALES")])
        let reloaded = expectation(description: "recalculated after store change")
        rig.model.onReload = { reloaded.fulfill() }
        try await rig.store.saveRules([assign])
        await fulfillment(of: [reloaded], timeout: 5)
        rig.model.onReload = nil
        let afterAssign = rig.model.result(for: day)
        XCTAssertGreaterThan(afterAssign?.totals["PRESALES"] ?? 0, 0)
        XCTAssertNil(afterAssign?.totals["ORCH"])
    }

    @MainActor
    func testPreviewDoesNotSave() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let event = utcDate(2026, 12, 22, 10, 0, calendar: calendar)
        let reader = FakeReader(name: "Git") { _, _ in
            ReaderResult(evidence: [Evidence(id: "c1", kind: .commit, start: event, project: "ORCH",
                                             machine: "TestMac")], note: "1 commit")
        }
        let rig = try await makeRig(readers: [ReaderSpec(reader: reader, kinds: [.commit])], now: now)
        defer { rig.cleanup() }
        await rig.model.start()
        let ran = await rig.model.runNow()
        XCTAssertTrue(ran)
        await rig.model.waitForPendingReloads()

        let day = DayKey("2026-12-22")
        let savedBefore = try await rig.store.rules()
        let candidate = [Rule(name: "No ORCH", action: .exclude, match: .init(projects: ["ORCH"]))]
        let preview = try await rig.model.preview(rules: candidate, days: [day])
        XCTAssertEqual(preview.days, [day])
        XCTAssertGreaterThan(preview.before["ORCH"] ?? 0, 0)
        XCTAssertNil(preview.after["ORCH"])
        let savedAfter = try await rig.store.rules()
        XCTAssertEqual(savedAfter, savedBefore)
        XCTAssertEqual(rig.model.rules, savedBefore)
        XCTAssertGreaterThan(rig.model.result(for: day)?.totals["ORCH"] ?? 0, 0)
    }

    @MainActor
    func testOneRunAtATime() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let gate = BlockingGate()
        let reader = FakeReader(name: "Slow") { _, _ in
            gate.enterAndWait()
            return ReaderResult(evidence: [], note: "done")
        }
        let rig = try await makeRig(readers: [ReaderSpec(reader: reader, kinds: [.commit])], now: now)
        defer { rig.cleanup() }
        await rig.model.start()

        let first = Task { await rig.model.runNow() }
        await gate.waitUntilStarted()
        let second = await rig.model.runNow()
        XCTAssertFalse(second)
        XCTAssertEqual(reader.callCount, 1)
        gate.release()
        let firstResult = await first.value
        XCTAssertTrue(firstResult)
        XCTAssertEqual(reader.callCount, 1)
    }

    @MainActor
    func testAppVersionChangeResetsSyncCursor() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let rig = try await makeRig(readers: [], now: now, appVersion: "2.0")
        defer { rig.cleanup() }
        try await rig.store.setSyncState(SyncState(cursor: 42, store: "srv"))
        rig.defaults.set("1.0", forKey: AppSettings.lastAppVersionKey)
        await rig.model.checkVersionForSyncCursor()
        let first = try await rig.store.syncState()
        XCTAssertEqual(first.cursor, 0)
        XCTAssertEqual(first.store, "srv")
        XCTAssertEqual(rig.defaults.string(forKey: AppSettings.lastAppVersionKey), "2.0")

        try await rig.store.setSyncState(SyncState(cursor: 7, store: "srv"))
        await rig.model.checkVersionForSyncCursor()
        let second = try await rig.store.syncState()
        XCTAssertEqual(second.cursor, 7)
    }

    @MainActor
    func testEvidenceForAllocationCarriesLocalDetail() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let event = utcDate(2026, 12, 22, 10, 0, calendar: calendar)
        let reader = FakeReader(name: "Git") { _, _ in
            ReaderResult(evidence: [Evidence(id: "c1", kind: .commit, start: event, project: "ORCH",
                                             machine: "TestMac", localDetail: "Design doc")],
                         note: "1 commit")
        }
        let rig = try await makeRig(readers: [ReaderSpec(reader: reader, kinds: [.commit])], now: now)
        defer { rig.cleanup() }
        await rig.model.start()
        let ran = await rig.model.runNow()
        XCTAssertTrue(ran)
        let day = DayKey("2026-12-22")
        let allocation = try XCTUnwrap(rig.model.result(for: day)?.allocations.first)
        let evidence = try await rig.model.evidence(for: allocation)
        XCTAssertEqual(evidence.map(\.id), ["c1"])
        XCTAssertEqual(evidence.first?.localDetail, "Design doc")
    }

    @MainActor
    func testCorrectionChangesResultAndCanBeRemoved() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let event = utcDate(2026, 12, 22, 10, 0, calendar: calendar)
        let reader = FakeReader(name: "Git") { _, _ in
            ReaderResult(evidence: [Evidence(id: "c1", kind: .commit, start: event, project: "ORCH",
                                             machine: "TestMac")], note: "1 commit")
        }
        let rig = try await makeRig(readers: [ReaderSpec(reader: reader, kinds: [.commit])], now: now)
        defer { rig.cleanup() }
        await rig.model.start()
        let ran = await rig.model.runNow()
        XCTAssertTrue(ran)
        let day = DayKey("2026-12-22")
        let start = utcDate(2026, 12, 22, 10, 0, calendar: calendar)
        let end = utcDate(2026, 12, 22, 10, 5, calendar: calendar)
        try await rig.model.correct(start: start, end: end, code: "PRESALES")
        XCTAssertGreaterThan(rig.model.result(for: day)?.totals["PRESALES"] ?? 0, 0)
        let interval = try XCTUnwrap(day.interval(calendar: calendar))
        let corrections = try await rig.store.corrections(in: interval)
        let correction = try XCTUnwrap(corrections.first)
        try await rig.model.removeCorrection(id: correction.id)
        XCTAssertNil(rig.model.result(for: day)?.totals["PRESALES"])
    }
}
