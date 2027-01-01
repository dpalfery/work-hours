import Foundation
import HoursCore
import HoursStore
import Testing
@testable import HoursApp

final class AppModelTests {
    private let calendar = utcCalendar()

    @MainActor
    private func makeRig(readers: [ReaderSpec], now: Date, appVersion: String = "1.0") async throws -> TestRig {
        try await TestRig(readers: readers, now: now, appVersion: appVersion)
    }

    @MainActor
    @Test func testFailingReaderKeepsEarlierEvidence() async throws {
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
        #expect(first)
        let day = DayKey("2026-12-22")
        let interval = try #require(day.interval(calendar: calendar))
        let before = try await rig.store.evidence(in: interval)
        #expect(before.map(\.id) == ["c1"])
        #expect(rig.model.readerStatuses.first?.error == nil)
        #expect(rig.model.readerStatuses.first?.lastSuccess == now)
        #expect(rig.model.readerStatuses.first?.note == "1 commit")

        reader.setHandler { _, _ in throw FakeError(message: "disk went away") }
        rig.clock.advance(120)
        let second = await rig.model.runNow()
        #expect(second)
        let after = try await rig.store.evidence(in: interval)
        #expect(after.map(\.id) == ["c1"])
        let status = try #require(rig.model.readerStatuses.first)
        #expect(status.error == "disk went away")
        #expect(status.lastSuccess == now)
        #expect(status.note == "1 commit")
    }

    @MainActor
    @Test func testNotInstalledIsNotAnError() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let reader = FakeReader(name: "Claude") { _, _ in
            throw ReaderError.notInstalled("claude")
        }
        let rig = try await makeRig(readers: [ReaderSpec(reader: reader, kinds: [.prompt])], now: now)
        defer { rig.cleanup() }
        await rig.model.start()
        let ran = await rig.model.runNow()
        #expect(ran)
        let status = try #require(rig.model.readerStatuses.first)
        #expect(status.error == nil)
        #expect(status.note == "Not installed")
        #expect(!(rig.model.problems.contains { $0.contains("Claude") }))
    }

    @MainActor
    @Test func testSharedKindGroupKeepsFailedReadersEvidenceAndAddsOthers() async throws {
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
        #expect(first)

        let day = DayKey("2026-12-22")
        let interval = try #require(day.interval(calendar: calendar))
        let initial = try await rig.store.evidence(in: interval)
        #expect(Set(initial.map(\.id)) == ["a1", "b1"])

        a.setHandler { _, _ in ReaderResult(evidence: [a2], note: "a2") }
        b.setHandler { _, _ in throw FakeError(message: "boom") }
        rig.clock.advance(60)
        let second = await rig.model.runNow()
        #expect(second)

        let after = try await rig.store.evidence(in: interval)
        let ids = Set(after.map(\.id))
        #expect(ids.contains("b1"), "the failed reader's earlier evidence must stay")
        #expect(ids.contains("a2"), "the other reader's new evidence is added")
        #expect(ids.contains("a1"))
        let statusA = try #require(rig.model.readerStatuses.first { $0.name == "Claude" })
        let statusB = try #require(rig.model.readerStatuses.first { $0.name == "Codex" })
        #expect(statusA.error == nil)
        #expect(statusB.error == "boom")
    }

    @MainActor
    @Test func testRunIntervalStartsAtOldestUnconfirmedDayInLastSeven() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let reader = FakeReader(name: "Git") { _, _ in ReaderResult(evidence: [], note: "none") }
        let rig = try await makeRig(readers: [ReaderSpec(reader: reader, kinds: [.commit])], now: now)
        defer { rig.cleanup() }
        rig.model.lastRun = utcDate(2026, 12, 21, 12, 0, calendar: calendar)
        await rig.model.start()
        let first = await rig.model.runNow()
        #expect(first)
        let firstInterval = try #require(reader.intervals.first)
        #expect(firstInterval.start == utcDate(2026, 12, 16, 0, 0, calendar: calendar))
        #expect(firstInterval.end == now)

        for dayText in ["2026-12-16", "2026-12-17", "2026-12-18"] {
            try await rig.model.confirm(day: DayKey(dayText))
        }
        rig.clock.advance(60)
        let second = await rig.model.runNow()
        #expect(second)
        let secondInterval = try #require(reader.intervals.last)
        #expect(secondInterval.start == utcDate(2026, 12, 19, 0, 0, calendar: calendar))
    }

    @MainActor
    @Test func testFirstLaunchAndLongAbsenceReadFurtherBack() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let reader = FakeReader(name: "Git") { _, _ in ReaderResult(evidence: [], note: "none") }
        let rig = try await makeRig(readers: [ReaderSpec(reader: reader, kinds: [.commit])], now: now)
        defer { rig.cleanup() }
        await rig.model.runNow()
        rig.model.lastRun = utcDate(2026, 12, 10, 12, 0, calendar: calendar)
        await rig.model.runNow()
        #expect(reader.intervals.map(\.start) == [utcDate(2026, 11, 21, calendar: calendar),
                                                       utcDate(2026, 12, 10, calendar: calendar)])
    }

    @MainActor
    @Test func testReadersUseSavedProjectsAndAChangeReadsAgain() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let reader = FakeReader(name: "Git") { _, context in
            ReaderResult(evidence: [], note: context.matcher.project(in: "zebra work") ?? "none")
        }
        let rig = try await makeRig(readers: [ReaderSpec(reader: reader, kinds: [.commit])], now: now)
        defer { rig.cleanup() }
        await rig.model.tick()
        #expect(rig.model.readerStatuses.first?.note == "none")
        try await rig.model.saveProjects([ProjectDefinition(name: "Zebra", patterns: ["zebra"])])
        await rig.model.tick()
        for _ in 0..<200 where rig.model.isRunning || reader.callCount < 2 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(rig.model.readerStatuses.first?.note == "Zebra")
        #expect(reader.intervals.last?.start == utcDate(2026, 11, 21, calendar: calendar))
    }

    @MainActor
    @Test func testConfirmedDayStaysFixed() async throws {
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
        #expect(ran)

        let day = DayKey("2026-12-22")
        let calculated = try #require(rig.model.result(for: day))
        #expect(calculated.totals["ORCH"] ?? 0 > 0)
        #expect(calculated.confirmedAt == nil)

        try await rig.model.confirm(day: day)
        let confirmed = try #require(rig.model.result(for: day))
        #expect(confirmed.confirmedAt != nil)
        let fixed = confirmed.allocations

        let exclude = Rule(name: "No ORCH", action: .exclude, match: .init(projects: ["ORCH"]))
        try await rig.model.saveRules([exclude])
        let afterRules = try #require(rig.model.result(for: day))
        #expect(afterRules.allocations == fixed)
        #expect(afterRules.confirmedAt == confirmed.confirmedAt)

        rig.clock.advance(300)
        let extra = Evidence(id: "c2", kind: .commit, start: event.addingTimeInterval(1800), project: "ORCH",
                             machine: "TestMac")
        reader.setHandler { _, _ in ReaderResult(evidence: [extra], note: "more") }
        let reran = await rig.model.runNow()
        #expect(reran)
        let afterEvidence = try #require(rig.model.result(for: day))
        #expect(afterEvidence.allocations == fixed)
        let stored = try await rig.store.confirmed(day)
        #expect(stored?.allocations == fixed)

        try await rig.model.unconfirm(day: day)
        let reopened = try #require(rig.model.result(for: day))
        #expect(reopened.confirmedAt == nil)
        #expect(reopened.totals.isEmpty)
    }

    @MainActor
    @Test func testRecalculatesAfterRuleChange() async throws {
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
        #expect(ran)
        await rig.model.waitForPendingReloads()

        let day = DayKey("2026-12-22")
        #expect(rig.model.result(for: day)?.totals["ORCH"] ?? 0 > 0)

        let exclude = Rule(name: "No ORCH", action: .exclude, match: .init(projects: ["ORCH"]))
        try await rig.model.saveRules([exclude])
        let afterExclude = rig.model.result(for: day)
        #expect(afterExclude?.totals.isEmpty ?? false)
        await rig.model.waitForPendingReloads()

        let assign = Rule(name: "ORCH to PRESALES", action: .assign, match: .init(projects: ["ORCH"]),
                          assign: [.init(code: "PRESALES")])
        let (reloaded, reloadedContinuation) = AsyncStream<Bool>.makeStream()
        rig.model.onReload = { reloadedContinuation.yield(true); reloadedContinuation.finish() }
        try await rig.store.saveRules([assign])
        let reloadedInTime = await withTaskGroup(of: Bool.self) { group in
            group.addTask {
                for await _ in reloaded { return true }
                return false
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(5))
                return false
            }
            let first = await group.next() ?? false
            group.cancelAll()
            return first
        }
        #expect(reloadedInTime)
        rig.model.onReload = nil
        let afterAssign = rig.model.result(for: day)
        #expect(afterAssign?.totals["PRESALES"] ?? 0 > 0)
        #expect(afterAssign?.totals["ORCH"] == nil)
    }

    @MainActor
    @Test func testPreviewDoesNotSave() async throws {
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
        #expect(ran)
        await rig.model.waitForPendingReloads()

        let day = DayKey("2026-12-22")
        let savedBefore = try await rig.store.rules()
        let candidate = [Rule(name: "No ORCH", action: .exclude, match: .init(projects: ["ORCH"]))]
        let preview = try await rig.model.preview(rules: candidate, days: [day])
        #expect(preview.days == [day])
        #expect(preview.before["ORCH"] ?? 0 > 0)
        #expect(preview.after["ORCH"] == nil)
        let savedAfter = try await rig.store.rules()
        #expect(savedAfter == savedBefore)
        #expect(rig.model.rules == savedBefore)
        #expect(rig.model.result(for: day)?.totals["ORCH"] ?? 0 > 0)
    }

    @MainActor
    @Test func testOneRunAtATime() async throws {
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
        #expect(!(second))
        #expect(reader.callCount == 1)
        gate.release()
        let firstResult = await first.value
        #expect(firstResult)
        #expect(reader.callCount == 1)
    }

    @MainActor
    @Test func testAppVersionChangeResetsSyncCursor() async throws {
        let now = utcDate(2026, 12, 22, 12, 0, calendar: calendar)
        let rig = try await makeRig(readers: [], now: now, appVersion: "2.0")
        defer { rig.cleanup() }
        try await rig.store.setSyncState(SyncState(cursor: 42, store: "srv"))
        rig.defaults.set("1.0", forKey: AppSettings.lastAppVersionKey)
        await rig.model.checkVersionForSyncCursor()
        let first = try await rig.store.syncState()
        #expect(first.cursor == 0)
        #expect(first.store == "srv")
        #expect(rig.defaults.string(forKey: AppSettings.lastAppVersionKey) == "2.0")

        try await rig.store.setSyncState(SyncState(cursor: 7, store: "srv"))
        await rig.model.checkVersionForSyncCursor()
        let second = try await rig.store.syncState()
        #expect(second.cursor == 7)
    }

    @MainActor
    @Test func testEvidenceForAllocationCarriesLocalDetail() async throws {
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
        #expect(ran)
        let day = DayKey("2026-12-22")
        let allocation = try #require(rig.model.result(for: day)?.allocations.first)
        let evidence = try await rig.model.evidence(for: allocation)
        #expect(evidence.map(\.id) == ["c1"])
        #expect(evidence.first?.localDetail == "Design doc")
    }

    @MainActor
    @Test func testCorrectionChangesResultAndCanBeRemoved() async throws {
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
        #expect(ran)
        let day = DayKey("2026-12-22")
        let start = utcDate(2026, 12, 22, 10, 0, calendar: calendar)
        let end = utcDate(2026, 12, 22, 10, 5, calendar: calendar)
        try await rig.model.correct(start: start, end: end, code: "PRESALES")
        #expect(rig.model.result(for: day)?.totals["PRESALES"] ?? 0 > 0)
        let interval = try #require(day.interval(calendar: calendar))
        let corrections = try await rig.store.corrections(in: interval)
        let correction = try #require(corrections.first)
        try await rig.model.removeCorrection(id: correction.id)
        #expect(rig.model.result(for: day)?.totals["PRESALES"] == nil)
    }
}
