import XCTest
import HoursCore
@testable import HoursEngine

// MARK: - Test helpers

private func testCalendar() -> Calendar {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "America/New_York")!
    c.locale = Locale(identifier: "en_US_POSIX")
    return c
}

private func at(_ day: String, _ time: String = "00:00", calendar: Calendar) -> Date {
    let d = day.split(separator: "-").map { Int($0)! }
    let t = time.split(separator: ":").map { Int($0)! }
    var c = DateComponents()
    c.year = d[0]; c.month = d[1]; c.day = d[2]
    c.hour = t[0]; c.minute = t[1]; c.second = 0
    return calendar.date(from: c)!
}

private func dayInterval(_ day: String, calendar: Calendar) -> DateInterval {
    DayKey(day).interval(calendar: calendar)!
}

private func ev(_ id: String, _ kind: Evidence.Kind, _ day: String, from: String, to: String? = nil,
                project: String? = nil, machine: String = "mac1", app: String? = nil,
                calendar: Calendar = testCalendar()) -> Evidence {
    let s = at(day, from, calendar: calendar)
    let e = to.map { at(day, $0, calendar: calendar) } ?? s
    return Evidence(id: id, kind: kind, start: s, end: e, project: project, machine: machine, app: app)
}

private func hours(_ seconds: TimeInterval) -> Double { seconds / 3600 }

private func assertNoOverlap(_ allocations: [Allocation], file: StaticString = #filePath, line: UInt = #line) {
    for i in 1..<max(allocations.count, 1) {
        XCTAssertLessThanOrEqual(allocations[i - 1].end, allocations[i].start, "Allocations overlap or are out of order", file: file, line: line)
    }
}

private func totalDuration(_ allocations: [Allocation]) -> TimeInterval {
    allocations.reduce(0) { $0 + $1.duration }
}

private func totalDuration(_ blocks: [WorkBlock]) -> TimeInterval {
    blocks.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) }
}

private func block(at date: Date, in blocks: [WorkBlock]) -> WorkBlock? {
    blocks.first { $0.start <= date && date < $0.end }
}

private struct SplitMix64 {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    mutating func int(_ range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(next() % span)
    }
    mutating func pick<T>(_ array: [T]) -> T {
        array[int(0...(array.count - 1))]
    }
}

private func shuffled<T>(_ input: [T], seed: UInt64) -> [T] {
    var rng = SplitMix64(state: seed)
    var a = input
    if a.count < 2 { return a }
    for i in stride(from: a.count - 1, through: 1, by: -1) {
        let j = rng.int(0...i)
        a.swapAt(i, j)
    }
    return a
}

// MARK: - Tests

final class HoursEngineTests: XCTestCase {

    // MARK: Blocks and presence

    func testDefaultPaperBoatRuleWeekdayAndSaturday() {
        let cal = testCalendar()
        let engine = Engine(calendar: cal, workday: Defaults.workday)
        let weekday = ev("call1", .call, "2026-12-22", from: "09:00", to: "12:30", project: "paper-boat", calendar: cal)
        let result = engine.result(for: DayKey("2026-12-22"), evidence: [weekday],
                                   rules: TestSetup.rules, codes: TestSetup.codes, corrections: [])
        XCTAssertEqual(result.totals["ORCH"], 2 * 3600)
        XCTAssertEqual(result.totals["PRESALES"], 1.5 * 3600)
        XCTAssertEqual(result.allocations.count, 2)
        XCTAssertEqual(result.allocations[0].code, "ORCH")
        XCTAssertEqual(result.allocations[0].start, at("2026-12-22", "09:00", calendar: cal))
        XCTAssertEqual(result.allocations[0].end, at("2026-12-22", "11:00", calendar: cal))
        XCTAssertEqual(result.allocations[0].ruleID, TestSetup.rules[0].id)
        XCTAssertEqual(result.allocations[0].decidedBy, "Paper-boat daytime")
        XCTAssertEqual(result.allocations[1].code, "PRESALES")
        XCTAssertEqual(result.allocations[1].start, at("2026-12-22", "11:00", calendar: cal))
        XCTAssertEqual(result.allocations[1].end, at("2026-12-22", "12:30", calendar: cal))

        let saturday = ev("call2", .call, "2026-12-19", from: "09:00", to: "12:30", project: "paper-boat", calendar: cal)
        let ignored = engine.result(for: DayKey("2026-12-19"), evidence: [saturday],
                                    rules: TestSetup.rules, codes: TestSetup.codes, corrections: [])
        XCTAssertTrue(ignored.totals.isEmpty)
        XCTAssertEqual(ignored.allocations.count, 1)
        XCTAssertEqual(ignored.allocations[0].status, .ignored)
        XCTAssertNil(ignored.allocations[0].code)
        XCTAssertEqual(ignored.allocations[0].ruleID, TestSetup.rules[0].id)
        XCTAssertEqual(ignored.allocations[0].duration, 3.5 * 3600)
    }

    func testCallOverlapUsesMoreTimeInClockHourThenName() {
        let cal = testCalendar()
        let engine = Engine(calendar: cal, workday: Defaults.workday)
        let day = "2026-12-22"
        // In the 9 o'clock hour, long has 20 minutes and short has 5.
        let short = ev("short", .call, day, from: "09:50", to: "09:55", project: "short", calendar: cal)
        let long = ev("long", .call, day, from: "09:40", to: "10:20", project: "long", calendar: cal)
        let blocks = engine.blocks(for: DayKey(day), evidence: [short, long])
        XCTAssertEqual(blocks.count, 1)
        XCTAssertEqual(blocks[0].project, "long")
        XCTAssertEqual(blocks[0].confidence, .high)
        XCTAssertEqual(blocks[0].reason, "Call")
        XCTAssertEqual(blocks[0].start, at(day, "09:40", calendar: cal))
        XCTAssertEqual(blocks[0].end, at(day, "10:20", calendar: cal))

        // Equal overlap: alphabetical name wins.
        let zeta = ev("zeta", .call, day, from: "11:00", to: "11:30", project: "zeta", calendar: cal)
        let alpha = ev("alpha", .call, day, from: "11:00", to: "11:30", project: "alpha", calendar: cal)
        let tied = engine.blocks(for: DayKey(day), evidence: [zeta, alpha])
        XCTAssertEqual(tied.count, 1)
        XCTAssertEqual(tied[0].project, "alpha")
    }

    func testJournalMeetingBeatsActivityAndNeedsNoPresence() {
        let cal = testCalendar()
        let engine = Engine(calendar: cal, workday: Defaults.workday)
        let day = "2026-12-22"
        let meeting = ev("m1", .journalMeeting, day, from: "09:00", to: "09:30", project: "Meet", calendar: cal)
        let commit = ev("c1", .commit, day, from: "09:10", project: "Proj", calendar: cal)
        let blocks = engine.blocks(for: DayKey(day), evidence: [meeting, commit])
        let meetingBlock = block(at: at(day, "09:15", calendar: cal), in: blocks)
        XCTAssertEqual(meetingBlock?.project, "Meet")
        XCTAssertEqual(meetingBlock?.confidence, .medium)
        XCTAssertEqual(meetingBlock?.reason, "Journal meeting")
        XCTAssertEqual(meetingBlock?.start, at(day, "09:00", calendar: cal))
        XCTAssertEqual(meetingBlock?.end, at(day, "09:30", calendar: cal))
        let earlyActivity = block(at: at(day, "08:57", calendar: cal), in: blocks)
        XCTAssertEqual(earlyActivity?.project, "Proj")
    }

    func testActivityRunJoinsWithinGapStartsWithLeadAndCountsKinds() {
        let cal = testCalendar()
        let engine = Engine(calendar: cal, workday: Defaults.workday)
        let day = "2026-12-22"
        let focus = ev("f1", .appFocus, day, from: "08:30", to: "12:00", app: "com.apple.Xcode", calendar: cal)
        let commit = ev("c1", .commit, day, from: "09:00", project: "P", calendar: cal)
        let prompt = ev("p1", .prompt, day, from: "09:20", project: "P", calendar: cal)
        let blocks = engine.blocks(for: DayKey(day), evidence: [focus, commit, prompt])
        let pBlocks = blocks.filter { $0.project == "P" }
        XCTAssertEqual(pBlocks.count, 1)
        XCTAssertEqual(pBlocks[0].project, "P")
        XCTAssertEqual(pBlocks[0].confidence, .high)
        XCTAssertEqual(pBlocks[0].start, at(day, "08:45", calendar: cal))
        XCTAssertEqual(pBlocks[0].end, at(day, "09:25", calendar: cal))
        XCTAssertTrue(pBlocks[0].reason.contains("1 commit"))
        XCTAssertTrue(pBlocks[0].reason.contains("1 prompt"))
        XCTAssertEqual(pBlocks[0].evidenceIDs, ["c1", "p1"])

        // A gap of more than 30 minutes starts a new run.
        let early = ev("c2", .commit, day, from: "11:00", project: "Q", calendar: cal)
        let late = ev("p2", .prompt, day, from: "11:31", project: "Q", calendar: cal)
        let split = engine.blocks(for: DayKey(day), evidence: [focus, early, late])
        let qBlocks = split.filter { $0.project == "Q" }
        XCTAssertEqual(qBlocks.count, 2)
        XCTAssertEqual(qBlocks[0].start, at(day, "10:45", calendar: cal))
        XCTAssertEqual(qBlocks[0].end, at(day, "11:05", calendar: cal))
        XCTAssertEqual(qBlocks[1].start, at(day, "11:15", calendar: cal))
        XCTAssertEqual(qBlocks[1].end, at(day, "11:35", calendar: cal))
        XCTAssertEqual(qBlocks[0].confidence, .medium)
        XCTAssertEqual(qBlocks[1].confidence, .medium)
    }

    func testWeakActivityRunNeedsThreeSignsAndIsLow() {
        let cal = testCalendar()
        let engine = Engine(calendar: cal, workday: Defaults.workday)
        let day = "2026-12-22"
        let focus = ev("f1", .appFocus, day, from: "08:30", to: "10:30", app: "com.apple.Safari", calendar: cal)
        let v1 = ev("v1", .webVisit, day, from: "09:00", project: "P", calendar: cal)
        let v2 = ev("v2", .webVisit, day, from: "09:10", project: "P", calendar: cal)
        let two = engine.blocks(for: DayKey(day), evidence: [focus, v1, v2])
        XCTAssertFalse(two.contains { $0.project == "P" })

        let v3 = ev("v3", .webVisit, day, from: "09:20", project: "P", calendar: cal)
        let three = engine.blocks(for: DayKey(day), evidence: [focus, v1, v2, v3])
        let p = three.filter { $0.project == "P" }
        XCTAssertEqual(p.count, 1)
        XCTAssertEqual(p[0].confidence, .low)
        XCTAssertEqual(p[0].start, at(day, "08:45", calendar: cal))
        XCTAssertEqual(p[0].end, at(day, "09:25", calendar: cal))
    }

    func testActivityCompetitionTierNearestThenName() {
        let cal = testCalendar()
        let engine = Engine(calendar: cal, workday: Defaults.workday)
        let day = "2026-12-22"
        let focus = ev("f0", .appFocus, day, from: "07:00", to: "18:00", app: "com.apple.Xcode", calendar: cal)

        // Tier: file edit beats git action and visits even with a later name.
        let git = ev("g", .gitAction, day, from: "10:00", project: "A-git", calendar: cal)
        let edit = ev("e", .fileEdit, day, from: "10:00", project: "Z-edit", calendar: cal)
        let w1 = ev("w1", .webVisit, day, from: "09:55", project: "M-web", calendar: cal)
        let w2 = ev("w2", .webVisit, day, from: "10:00", project: "M-web", calendar: cal)
        let w3 = ev("w3", .webVisit, day, from: "10:05", project: "M-web", calendar: cal)
        let tiered = engine.blocks(for: DayKey(day), evidence: [focus, git, edit, w1, w2, w3])
        let atTen = block(at: at(day, "10:00", calendar: cal), in: tiered)
        XCTAssertEqual(atTen?.project, "Z-edit")
        XCTAssertEqual(atTen?.confidence, Confidence.medium)
        XCTAssertNil(tiered.first { $0.project == "A-git" })

        // Nearest sign wins when tier matches.
        let a = ev("a", .commit, day, from: "13:05", project: "Alpha", calendar: cal)
        let b = ev("b", .commit, day, from: "13:00", project: "Beta", calendar: cal)
        let nearest = engine.blocks(for: DayKey(day), evidence: [focus, a, b])
        XCTAssertEqual(block(at: at(day, "13:00", calendar: cal), in: nearest)?.project, "Beta")
        XCTAssertEqual(block(at: at(day, "13:05", calendar: cal), in: nearest)?.project, "Alpha")

        // Same tier and distance: name wins.
        let c = ev("c", .commit, day, from: "15:00", project: "Zed", calendar: cal)
        let d = ev("d", .commit, day, from: "15:00", project: "Bee", calendar: cal)
        let named = engine.blocks(for: DayKey(day), evidence: [focus, c, d])
        XCTAssertEqual(block(at: at(day, "15:00", calendar: cal), in: named)?.project, "Bee")
    }

    func testPresenceStretchPresentBlockTailAndPlanned() {
        let cal = testCalendar()
        let engine = Engine(calendar: cal, workday: Defaults.workday)
        let day = "2026-12-22"
        let focus = ev("f1", .appFocus, day, from: "10:00", to: "10:05", app: "com.apple.TextEdit", calendar: cal)
        let present = engine.blocks(for: DayKey(day), evidence: [focus])
        XCTAssertEqual(present.count, 1)
        XCTAssertNil(present[0].project)
        XCTAssertEqual(present[0].confidence, .low)
        XCTAssertEqual(present[0].reason, "At Mac")
        XCTAssertEqual(present[0].start, at(day, "09:50", calendar: cal))
        XCTAssertEqual(present[0].end, at(day, "10:15", calendar: cal))
        XCTAssertEqual(present[0].evidenceIDs, ["f1"])

        let tail = ev("t1", .callTail, day, from: "11:00", to: "11:10", project: "P", calendar: cal)
        let planned = ev("pl1", .plannedMeeting, day, from: "12:00", to: "12:30", project: "Q", calendar: cal)
        let noPresence = engine.blocks(for: DayKey(day), evidence: [tail, planned])
        XCTAssertTrue(noPresence.isEmpty)

        let focus2 = ev("f2", .appFocus, day, from: "11:00", to: "11:05", app: "com.apple.TextEdit", calendar: cal)
        let focus3 = ev("f3", .appFocus, day, from: "12:00", to: "12:30", app: "com.apple.TextEdit", calendar: cal)
        let withPresence = engine.blocks(for: DayKey(day), evidence: [tail, planned, focus2, focus3])
        let tailBlock = withPresence.first { $0.project == "P" }
        XCTAssertEqual(tailBlock?.confidence, Confidence.low)
        XCTAssertEqual(tailBlock?.reason, "Recording tail")
        XCTAssertEqual(tailBlock?.start, at(day, "11:00", calendar: cal))
        XCTAssertEqual(tailBlock?.end, at(day, "11:10", calendar: cal))
        let plannedBlock = withPresence.first { $0.project == "Q" }
        XCTAssertEqual(plannedBlock?.confidence, Confidence.low)
        XCTAssertEqual(plannedBlock?.reason, "Planned meeting")
        XCTAssertEqual(plannedBlock?.start, at(day, "12:00", calendar: cal))
        XCTAssertEqual(plannedBlock?.end, at(day, "12:30", calendar: cal))
    }

    func testActivityOnCoveredMacNeedsItsOwnPresenceAndUncoveredMacIsCappedMedium() {
        let cal = testCalendar()
        let engine = Engine(calendar: cal, workday: Defaults.workday)
        let day = "2026-12-22"
        // mac1 reported app use only in the morning; its 15:00 commit is not near presence.
        let morning = ev("f1", .appFocus, day, from: "08:00", to: "08:05", machine: "mac1", app: "com.apple.Xcode", calendar: cal)
        let awayCommit = ev("c1", .commit, day, from: "15:00", project: "P", machine: "mac1", calendar: cal)
        let noP = engine.blocks(for: DayKey(day), evidence: [morning, awayCommit])
        XCTAssertNil(noP.first { $0.project == "P" })

        // mac2 reported no app use that day: its activity is accepted but capped at medium.
        let m2commit = ev("c2", .commit, day, from: "15:00", project: "Q", machine: "mac2", calendar: cal)
        let m2prompt = ev("p2", .prompt, day, from: "15:05", project: "Q", machine: "mac2", calendar: cal)
        let capped = engine.blocks(for: DayKey(day), evidence: [morning, m2commit, m2prompt])
        let q = capped.first { $0.project == "Q" }
        XCTAssertNotNil(q)
        XCTAssertEqual(q?.confidence, Confidence.medium)
    }

    func testFileEvidenceNeedsPresenceOnAnyMacButAcceptedWhenNoneReported() {
        let cal = testCalendar()
        let engine = Engine(calendar: cal, workday: Defaults.workday)
        let day = "2026-12-22"
        // mac1 reported app use in the morning only; mac2's file edit at 15:00 has no presence anywhere.
        let morning = ev("f1", .appFocus, day, from: "08:00", to: "08:05", machine: "mac1", app: "com.apple.Xcode", calendar: cal)
        let edit = ev("e1", .fileEdit, day, from: "15:00", project: "P", machine: "mac2", calendar: cal)
        let rejected = engine.blocks(for: DayKey(day), evidence: [morning, edit])
        XCTAssertNil(rejected.first { $0.project == "P" })

        // Presence on mac1 is enough for file evidence from mac2, capped because mac2 reported no app use.
        let afternoon = ev("f2", .appFocus, day, from: "14:55", to: "15:00", machine: "mac1", app: "com.apple.TextEdit", calendar: cal)
        let accepted = engine.blocks(for: DayKey(day), evidence: [morning, edit, afternoon])
        let p = accepted.first { $0.project == "P" }
        XCTAssertNotNil(p)
        XCTAssertEqual(p?.confidence, Confidence.medium)

        // When no Mac reported app use, file evidence is accepted; two kinds would be high, capped to medium.
        let edit2 = ev("e2", .fileEdit, day, from: "16:00", project: "R", machine: "mac2", calendar: cal)
        let shared = ev("s2", .fileShared, day, from: "16:05", project: "R", machine: "mac1", calendar: cal)
        let acceptedNoReport = engine.blocks(for: DayKey(day), evidence: [edit2, shared])
        let r = acceptedNoReport.first { $0.project == "R" }
        XCTAssertNotNil(r)
        XCTAssertEqual(r?.confidence, Confidence.medium)
    }

    func testAgentActivityOnlyAddsToReasonAndJournalNoteRaisesOnce() {
        let cal = testCalendar()
        let engine = Engine(calendar: cal, workday: Defaults.workday)
        let day = "2026-12-22"
        let focus = ev("f1", .appFocus, day, from: "09:00", to: "10:30", app: "com.apple.Xcode", calendar: cal)
        let agent = ev("a1", .agentActivity, day, from: "09:00", to: "09:30", project: "P", calendar: cal)
        let onlyAgent = engine.blocks(for: DayKey(day), evidence: [focus, agent])
        XCTAssertEqual(onlyAgent.count, 1)
        XCTAssertNil(onlyAgent[0].project)
        XCTAssertEqual(onlyAgent[0].reason, "At Mac")

        let commit = ev("c1", .commit, day, from: "09:10", project: "P", calendar: cal)
        let withAgent = engine.blocks(for: DayKey(day), evidence: [focus, agent, commit])
        let pBlock = withAgent.first { $0.project == "P" }
        XCTAssertEqual(pBlock?.confidence, Confidence.medium)
        XCTAssertTrue(pBlock?.reason.contains("agent") ?? false)

        let note1 = ev("n1", .journalNote, day, from: "09:05", to: "09:20", project: "P", calendar: cal)
        let note2 = ev("n2", .journalNote, day, from: "09:22", to: "09:30", project: "P", calendar: cal)
        let otherNote = ev("n3", .journalNote, day, from: "09:05", to: "09:20", project: "Other", calendar: cal)
        let raised = engine.blocks(for: DayKey(day), evidence: [focus, commit, note1, note2, otherNote])
        let raisedBlock = raised.first { $0.project == "P" }
        XCTAssertEqual(raisedBlock?.confidence, Confidence.high)
    }

    // MARK: Allocation

    func testRuleOrderFallbacksAndDefaultCodes() {
        let cal = testCalendar()
        let engine = Engine(calendar: cal, workday: Defaults.workday)
        let day = "2026-12-22"
        let block = WorkBlock(start: at(day, "09:00", calendar: cal), end: at(day, "10:30", calendar: cal),
                              project: "P", confidence: .high, reason: "Call", evidenceIDs: ["x"])
        let codes = [
            TimeCode(code: "A", name: "A", projects: ["P"]),
            TimeCode(code: "B", name: "B", projects: ["P"]),
        ]

        // First enabled rule wins; disabled rules are skipped.
        let disabled = Rule(name: "Disabled", enabled: false, match: .init(projects: ["P"]), assign: [.init(code: "B")])
        let first = Rule(name: "First", match: .init(projects: ["P"]), assign: [.init(code: "A")])
        let second = Rule(name: "Second", match: .init(projects: ["P"]), assign: [.init(code: "B")])
        let picked = engine.allocate([block], day: DayKey(day), rules: [disabled, first, second], codes: codes, corrections: [])
        XCTAssertEqual(picked.allocations.map(\.code), ["A"])
        XCTAssertEqual(picked.allocations.map(\.ruleID), [first.id])

        // Exclude gives ignored.
        let exclude = Rule(name: "Exclude P", action: .exclude, match: .init(projects: ["P"]))
        let excluded = engine.allocate([block], day: DayKey(day), rules: [exclude, first], codes: codes, corrections: [])
        XCTAssertEqual(excluded.allocations.count, 1)
        XCTAssertEqual(excluded.allocations[0].status, .ignored)
        XCTAssertNil(excluded.allocations[0].code)
        XCTAssertEqual(excluded.allocations[0].ruleID, exclude.id)

        // leftover review, ignore and nextRule.
        let capped = Rule(name: "Capped", match: .init(projects: ["P"]),
                          assign: [.init(code: "A", maxHoursPerDay: 1)], leftover: .review)
        let leftoverReview = engine.allocate([block], day: DayKey(day), rules: [capped], codes: codes, corrections: [])
        XCTAssertEqual(leftoverReview.allocations.count, 2)
        XCTAssertEqual(leftoverReview.allocations[0].status, .assigned)
        XCTAssertEqual(leftoverReview.allocations[0].code, "A")
        XCTAssertEqual(leftoverReview.allocations[0].duration, 3600)
        XCTAssertEqual(leftoverReview.allocations[1].status, .review)
        XCTAssertNil(leftoverReview.allocations[1].code)
        XCTAssertEqual(leftoverReview.allocations[1].duration, 1800)

        let cappedIgnore = Rule(name: "Capped2", match: .init(projects: ["P"]),
                                assign: [.init(code: "A", maxHoursPerDay: 1)], leftover: .ignore)
        let leftoverIgnore = engine.allocate([block], day: DayKey(day), rules: [cappedIgnore], codes: codes, corrections: [])
        XCTAssertEqual(leftoverIgnore.allocations.last?.status, .ignored)

        let cappedNext = Rule(name: "Capped3", match: .init(projects: ["P"]),
                              assign: [.init(code: "A", maxHoursPerDay: 1)], leftover: .nextRule)
        let next = Rule(name: "Next", match: .init(projects: ["P"]), assign: [.init(code: "B")])
        let leftoverNext = engine.allocate([block], day: DayKey(day), rules: [cappedNext, next], codes: codes, corrections: [])
        XCTAssertEqual(leftoverNext.allocations.map(\.code), ["A", "B"])
        XCTAssertEqual(leftoverNext.allocations.last?.duration, 1800)
        XCTAssertEqual(leftoverNext.allocations.last?.ruleID, next.id)

        // outsideWindow fallbacks ignore, review and nextRule.
        let windowed = Rule(name: "Windowed", match: .init(projects: ["P"]),
                            when: .init(days: Weekday.workdays, from: "08:00", to: "09:30"),
                            assign: [.init(code: "A")], outsideWindow: .ignore)
        let split = engine.allocate([block], day: DayKey(day), rules: [windowed], codes: codes, corrections: [])
        XCTAssertEqual(split.allocations.count, 2)
        XCTAssertEqual(split.allocations[0].code, "A")
        XCTAssertEqual(split.allocations[0].duration, 1800)
        XCTAssertEqual(split.allocations[1].status, .ignored)
        XCTAssertEqual(split.allocations[1].duration, 3600)

        let windowedReview = Rule(name: "Windowed2", match: .init(projects: ["P"]),
                                  when: .init(days: Weekday.workdays, from: "08:00", to: "09:30"),
                                  assign: [.init(code: "A")], outsideWindow: .review)
        let reviewed = engine.allocate([block], day: DayKey(day), rules: [windowedReview], codes: codes, corrections: [])
        XCTAssertEqual(reviewed.allocations.last?.status, .review)

        let windowedNext = Rule(name: "Windowed3", match: .init(projects: ["P"]),
                                when: .init(days: Weekday.workdays, from: "08:00", to: "09:30"),
                                assign: [.init(code: "A")], outsideWindow: .nextRule)
        let fallthroughRule = Rule(name: "Fallback", match: .init(projects: ["P"]), assign: [.init(code: "B")])
        let fellThrough = engine.allocate([block], day: DayKey(day), rules: [windowedNext, fallthroughRule], codes: codes, corrections: [])
        XCTAssertEqual(fellThrough.allocations.map(\.code), ["A", "B"])
        XCTAssertEqual(fellThrough.allocations[1].ruleID, fallthroughRule.id)

        // Default code, missing code, no project, repo and Private.
        let defaultP = engine.allocate([block], day: DayKey(day), rules: [], codes: codes, corrections: [])
        XCTAssertEqual(defaultP.allocations.map(\.code), ["A"])
        XCTAssertEqual(defaultP.allocations.first?.decidedBy, "Default for A")
        XCTAssertNil(defaultP.allocations.first?.ruleID)

        let inactive = [
            TimeCode(code: "A", name: "A", projects: ["P"], active: false),
            TimeCode(code: "B", name: "B", projects: ["P"]),
        ]
        let defaultInactive = engine.allocate([block], day: DayKey(day), rules: [], codes: inactive, corrections: [])
        XCTAssertEqual(defaultInactive.allocations.map(\.code), ["B"])

        let unknownBlock = WorkBlock(start: at(day, "09:00", calendar: cal), end: at(day, "10:00", calendar: cal),
                                     project: "Unknown", confidence: .medium, reason: "x", evidenceIDs: [])
        let unknown = engine.allocate([unknownBlock], day: DayKey(day), rules: [], codes: codes, corrections: [])
        XCTAssertEqual(unknown.allocations.first?.status, .review)
        XCTAssertNil(unknown.allocations.first?.code)
        XCTAssertEqual(unknown.allocations.first?.decidedBy, "No rule or code")

        let nilBlock = WorkBlock(start: at(day, "09:00", calendar: cal), end: at(day, "10:00", calendar: cal),
                                 project: nil, confidence: .low, reason: "At Mac", evidenceIDs: [])
        let nilAlloc = engine.allocate([nilBlock], day: DayKey(day), rules: [first], codes: codes, corrections: [])
        XCTAssertEqual(nilAlloc.allocations.first?.status, .review)
        XCTAssertEqual(nilAlloc.allocations.first?.decidedBy, "No rule or code")

        let repoBlock = WorkBlock(start: at(day, "09:00", calendar: cal), end: at(day, "10:00", calendar: cal),
                                  project: "repo:scratch", confidence: .medium, reason: "x", evidenceIDs: [])
        let repo = engine.allocate([repoBlock], day: DayKey(day), rules: [], codes: codes, corrections: [])
        XCTAssertEqual(repo.allocations.first?.status, .ignored)

        let privateBlock = WorkBlock(start: at(day, "09:00", calendar: cal), end: at(day, "10:00", calendar: cal),
                                     project: "Private", confidence: .medium, reason: "x", evidenceIDs: [])
        let priv = engine.allocate([privateBlock], day: DayKey(day), rules: [], codes: codes, corrections: [])
        XCTAssertEqual(priv.allocations.first?.status, .ignored)
    }

    func testCapsArePerRuleAndCodePerDayAndMissingStepCodeIsReview() {
        let cal = testCalendar()
        let engine = Engine(calendar: cal, workday: Defaults.workday)
        let day = "2026-12-22"
        let blocks = [
            WorkBlock(start: at(day, "09:00", calendar: cal), end: at(day, "10:00", calendar: cal),
                      project: "P", confidence: .high, reason: "Call", evidenceIDs: []),
            WorkBlock(start: at(day, "10:00", calendar: cal), end: at(day, "10:30", calendar: cal),
                      project: "P", confidence: .high, reason: "Call", evidenceIDs: []),
        ]
        let codes = [TimeCode(code: "A", name: "A"), TimeCode(code: "B", name: "B")]
        let rule = Rule(name: "R", match: .init(projects: ["P"]),
                        assign: [.init(code: "A", maxHoursPerDay: 1), .init(code: "B")])
        let result = engine.allocate(blocks, day: DayKey(day), rules: [rule], codes: codes, corrections: [])
        XCTAssertEqual(result.allocations.map(\.code), ["A", "B"])
        XCTAssertEqual(result.allocations.map(\.duration), [3600, 1800])

        let missing = Rule(name: "Missing", match: .init(projects: ["P"]), assign: [.init(code: "GONE")])
        let missingResult = engine.allocate(blocks.prefix(1).map { $0 }, day: DayKey(day), rules: [missing], codes: codes, corrections: [])
        XCTAssertEqual(missingResult.allocations.count, 1)
        XCTAssertEqual(missingResult.allocations[0].status, .review)
        XCTAssertNil(missingResult.allocations[0].code)
        XCTAssertEqual(missingResult.allocations[0].ruleID, missing.id)

        let inactiveCodes = [TimeCode(code: "A", name: "A", active: false)]
        let inactiveRule = Rule(name: "Inactive", match: .init(projects: ["P"]), assign: [.init(code: "A")])
        let inactiveResult = engine.allocate(blocks.prefix(1).map { $0 }, day: DayKey(day), rules: [inactiveRule], codes: inactiveCodes, corrections: [])
        XCTAssertEqual(inactiveResult.allocations.first?.status, .review)
        XCTAssertNil(inactiveResult.allocations.first?.code)

        // Missing capped step gives review for its cap, then the next valid step books the rest.
        let mixed = Rule(name: "Mixed", match: .init(projects: ["P"]),
                         assign: [.init(code: "GONE", maxHoursPerDay: 1), .init(code: "A")])
        let mixedResult = engine.allocate(
            [WorkBlock(start: at(day, "09:00", calendar: cal), end: at(day, "10:30", calendar: cal),
                       project: "P", confidence: .high, reason: "Call", evidenceIDs: [])],
            day: DayKey(day), rules: [mixed], codes: codes, corrections: [])
        XCTAssertEqual(mixedResult.allocations.map(\.status), [.review, .assigned])
        XCTAssertEqual(mixedResult.allocations.map(\.duration), [3600, 1800])
        XCTAssertEqual(mixedResult.allocations.last?.code, "A")
    }

    func testCorrectionsBeatRulesAndKeepTotal() {
        let cal = testCalendar()
        let engine = Engine(calendar: cal, workday: Defaults.workday)
        let day = "2026-12-22"
        let block = WorkBlock(start: at(day, "09:00", calendar: cal), end: at(day, "11:00", calendar: cal),
                              project: "P", confidence: .medium, reason: "3 commits", evidenceIDs: ["c1"])
        let codes = [TimeCode(code: "A", name: "A"), TimeCode(code: "B", name: "B")]
        let rule = Rule(name: "R", match: .init(projects: ["P"]), assign: [.init(code: "A")])
        let corrections = [
            Correction(start: at(day, "10:00", calendar: cal), end: at(day, "10:30", calendar: cal), code: "B"),
            Correction(start: at(day, "09:30", calendar: cal), end: at(day, "09:45", calendar: cal), code: nil),
            Correction(start: at(day, "12:00", calendar: cal), end: at(day, "13:00", calendar: cal), code: "B"),
        ]
        let result = engine.allocate([block], day: DayKey(day), rules: [rule], codes: codes, corrections: corrections)
        XCTAssertEqual(result.allocations.count, 6)
        XCTAssertEqual(result.allocations.map(\.status), [.assigned, .ignored, .assigned, .assigned, .assigned, .assigned])
        XCTAssertEqual(result.allocations.map(\.code), ["A", nil, "A", "B", "A", "B"])
        XCTAssertEqual(result.allocations.map(\.decidedBy),
                       ["R", "Corrected by you", "R", "Corrected by you", "R", "Added by you"])
        XCTAssertEqual(result.allocations.map(\.duration), [1800, 900, 900, 1800, 1800, 3600])
        XCTAssertEqual(totalDuration(result.allocations), totalDuration([block]) + 3600)
        assertNoOverlap(result.allocations)
        for allocation in result.allocations.prefix(5) {
            XCTAssertEqual(allocation.project, "P")
            XCTAssertEqual(allocation.reason, "3 commits")
            XCTAssertEqual(allocation.evidenceIDs, ["c1"])
        }
        let added = result.allocations[5]
        XCTAssertNil(added.project)
        XCTAssertEqual(added.confidence, .high)
        XCTAssertEqual(added.decidedBy, "Added by you")
        XCTAssertEqual(added.start, at(day, "12:00", calendar: cal))
        XCTAssertEqual(added.end, at(day, "13:00", calendar: cal))
        XCTAssertTrue(added.evidenceIDs.isEmpty)
    }

    func testCorrectionWithCodeAddsUncoveredTimeOnly() {
        let cal = testCalendar()
        let engine = Engine(calendar: cal, workday: Defaults.workday)
        let day = "2026-12-22"
        let block = WorkBlock(start: at(day, "09:00", calendar: cal), end: at(day, "10:00", calendar: cal),
                              project: "P", confidence: .medium, reason: "2 commits", evidenceIDs: ["c1"])
        let codes = [TimeCode(code: "A", name: "A"), TimeCode(code: "B", name: "B")]
        let rule = Rule(name: "R", match: .init(projects: ["P"]), assign: [.init(code: "A")])
        let correction = Correction(start: at(day, "09:30", calendar: cal),
                                    end: at(day, "11:00", calendar: cal), code: "B")
        let result = engine.allocate([block], day: DayKey(day), rules: [rule], codes: codes,
                                     corrections: [correction])
        XCTAssertEqual(result.allocations.count, 3)
        assertNoOverlap(result.allocations)
        XCTAssertEqual(result.allocations.map(\.start), [
            at(day, "09:00", calendar: cal), at(day, "09:30", calendar: cal), at(day, "10:00", calendar: cal),
        ])
        XCTAssertEqual(result.allocations[0].code, "A")
        XCTAssertEqual(result.allocations[0].decidedBy, "R")
        XCTAssertEqual(result.allocations[1].code, "B")
        XCTAssertEqual(result.allocations[1].project, "P")
        XCTAssertEqual(result.allocations[1].decidedBy, "Corrected by you")
        XCTAssertEqual(result.allocations[1].confidence, .medium)
        XCTAssertEqual(result.allocations[2].code, "B")
        XCTAssertNil(result.allocations[2].project)
        XCTAssertEqual(result.allocations[2].decidedBy, "Added by you")
        XCTAssertEqual(result.allocations[2].confidence, .high)
        XCTAssertEqual(result.allocations[2].start, at(day, "10:00", calendar: cal))
        XCTAssertEqual(result.allocations[2].end, at(day, "11:00", calendar: cal))
        XCTAssertEqual(totalDuration(result.allocations), 2 * 3600)
    }

    func testNotWorkCorrectionDoesNotAddEmptyTime() {
        let cal = testCalendar()
        let engine = Engine(calendar: cal, workday: Defaults.workday)
        let day = "2026-12-22"
        let correction = Correction(start: at(day, "12:00", calendar: cal),
                                    end: at(day, "13:00", calendar: cal), code: nil)
        let result = engine.allocate([], day: DayKey(day), rules: [], codes: [],
                                     corrections: [correction])
        XCTAssertTrue(result.allocations.isEmpty)
    }

    func testOverlappingAddedCorrectionsDoNotOverlapAndStayInDay() {
        let cal = testCalendar()
        let engine = Engine(calendar: cal, workday: Defaults.workday)
        let day = "2026-12-22"
        let codes = [TimeCode(code: "A", name: "A"), TimeCode(code: "B", name: "B")]
        let first = Correction(id: UUID(uuidString: "00000000-0000-4000-8000-000000000001")!,
                               start: at(day, "08:00", calendar: cal),
                               end: at(day, "12:00", calendar: cal), code: "A")
        let second = Correction(id: UUID(uuidString: "00000000-0000-4000-8000-000000000002")!,
                                start: at(day, "10:00", calendar: cal),
                                end: at(day, "14:00", calendar: cal), code: "B")
        let acrossMidnight = Correction(start: at(day, "23:00", calendar: cal),
                                        end: at("2026-12-23", "01:00", calendar: cal), code: "A")
        let result = engine.allocate([], day: DayKey(day), rules: [], codes: codes,
                                     corrections: [second, acrossMidnight, first])
        assertNoOverlap(result.allocations)
        XCTAssertEqual(result.allocations.map(\.start), [
            at(day, "08:00", calendar: cal), at(day, "10:00", calendar: cal),
            at(day, "12:00", calendar: cal), at(day, "23:00", calendar: cal),
        ])
        XCTAssertEqual(result.allocations.map(\.code), ["A", "B", "B", "A"])
        XCTAssertEqual(result.allocations.last?.end, at("2026-12-23", "00:00", calendar: cal))
        XCTAssertTrue(result.allocations.allSatisfy { $0.confidence == .high && $0.decidedBy == "Added by you" })
        XCTAssertEqual(totalDuration(result.allocations), 7 * 3600)
    }

    func testRuleWindowSplitsAtEdgesAndClockChangeDays() throws {
        let cal = testCalendar()
        let engine = Engine(calendar: cal, workday: Defaults.workday)
        let day = "2026-12-22"
        let block = WorkBlock(start: at(day, "17:30", calendar: cal), end: at(day, "18:30", calendar: cal),
                              project: "P", confidence: .high, reason: "Call", evidenceIDs: [])
        let codes = [TimeCode(code: "A", name: "A")]
        let rule = Rule(name: "Day", match: .init(projects: ["P"]),
                        when: .init(days: Weekday.allCases, from: "08:00", to: "18:00"),
                        assign: [.init(code: "A")], outsideWindow: .ignore)
        let result = engine.allocate([block], day: DayKey(day), rules: [rule], codes: codes, corrections: [])
        XCTAssertEqual(result.allocations.count, 2)
        XCTAssertEqual(result.allocations[0].end, at(day, "18:00", calendar: cal))
        XCTAssertEqual(result.allocations[0].code, "A")
        XCTAssertEqual(result.allocations[1].start, at(day, "18:00", calendar: cal))
        XCTAssertEqual(result.allocations[1].status, .ignored)

        // Spring forward: 23 hour day; fall back: 25 hour day.
        for (dstDay, expectedHours) in [("2026-03-08", 23.0), ("2026-11-01", 25.0)] {
            let interval = dayInterval(dstDay, calendar: cal)
            XCTAssertEqual(interval.duration, expectedHours * 3600)
            let call = Evidence(id: "full", kind: .call, start: interval.start, end: interval.end,
                                project: "P", machine: "mac1")
            let blocks = engine.blocks(for: DayKey(dstDay), evidence: [call])
            XCTAssertEqual(blocks.count, 1)
            XCTAssertEqual(blocks[0].start, interval.start)
            XCTAssertEqual(blocks[0].end, interval.end)
            let allDayRule = Rule(name: "All", match: .init(projects: ["P"]), assign: [.init(code: "A")])
            let allocated = engine.allocate(blocks, day: DayKey(dstDay), rules: [allDayRule], codes: codes, corrections: [])
            XCTAssertEqual(totalDuration(allocated.allocations), expectedHours * 3600)
            XCTAssertEqual(allocated.allocations.count, 1)

            let dayRule = Rule(name: "Day", match: .init(projects: ["P"]),
                               when: .init(days: Weekday.allCases, from: "08:00", to: "18:00"),
                               assign: [.init(code: "A")], outsideWindow: .ignore)
            let dayAllocated = engine.allocate(blocks, day: DayKey(dstDay), rules: [dayRule], codes: codes, corrections: [])
            XCTAssertEqual(dayAllocated.totals["A"], 10 * 3600)
        }
    }

    func testDefaultRuleCapsOnceInsideItsWindowAndIgnoresTheRest() {
        let cal = testCalendar()
        let engine = Engine(calendar: cal, workday: Defaults.workday)
        func result(_ from: String, _ to: String) -> DayResult {
            engine.result(for: DayKey("2026-12-22"),
                          evidence: [ev("c", .call, "2026-12-22", from: from, to: to, project: "paper-boat", calendar: cal)],
                          rules: TestSetup.rules, codes: TestSetup.codes, corrections: [])
        }
        let long = result("07:00", "19:00")
        XCTAssertEqual(long.totals, ["ORCH": 2 * 3600, "PRESALES": 8 * 3600])
        XCTAssertEqual(long.allocations.filter { $0.status == .ignored }.map(\.duration), [3600, 3600])
        XCTAssertEqual(result("07:00", "09:00").totals, ["ORCH": 3600])
    }

    func testRuleWindowInTheRepeatedAndSkippedHour() {
        let cal = testCalendar()
        let engine = Engine(calendar: cal, workday: Defaults.workday)
        let codes = [TimeCode(code: "A", name: "A")]
        for (day, from, to, hours) in [("2026-11-01", "01:00", "03:00", 3.0), ("2026-03-08", "01:30", "03:30", 1.0)] {
            let interval = dayInterval(day, calendar: cal)
            let block = WorkBlock(start: interval.start, end: interval.end, project: "P", confidence: .high,
                                  reason: "Call", evidenceIDs: [])
            let rule = Rule(name: "Night", match: .init(projects: ["P"]),
                            when: .init(days: Weekday.allCases, from: from, to: to),
                            assign: [.init(code: "A")], outsideWindow: .ignore)
            let result = engine.allocate([block], day: DayKey(day), rules: [rule], codes: codes, corrections: [])
            XCTAssertEqual(result.totals["A"], hours * 3600, day)
            XCTAssertEqual(totalDuration(result.allocations), interval.duration)
        }
    }

    func testRuleWithoutProjectsIsAProblem() {
        var rule = TestSetup.rules[0]
        rule.match.projects = []
        XCTAssertEqual(RuleValidator.problems(in: rule, codes: TestSetup.codes, projects: ["paper-boat"]),
                       ["No projects selected"])
    }

    func testEvidenceCrossingMidnightIsSplitByDay() {
        let cal = testCalendar()
        let engine = Engine(calendar: cal, workday: Defaults.workday)
        let call = Evidence(id: "midnight", kind: .call,
                            start: at("2026-12-22", "23:50", calendar: cal),
                            end: at("2026-12-23", "00:10", calendar: cal),
                            project: "P", machine: "mac1")
        let day22 = engine.blocks(for: DayKey("2026-12-22"), evidence: [call])
        let day23 = engine.blocks(for: DayKey("2026-12-23"), evidence: [call])
        XCTAssertEqual(day22.count, 1)
        XCTAssertEqual(day22[0].start, at("2026-12-22", "23:50", calendar: cal))
        XCTAssertEqual(day22[0].end, at("2026-12-23", "00:00", calendar: cal))
        XCTAssertEqual(day23.count, 1)
        XCTAssertEqual(day23[0].start, at("2026-12-23", "00:00", calendar: cal))
        XCTAssertEqual(day23[0].end, at("2026-12-23", "00:10", calendar: cal))

        let rule = Rule(name: "All", match: .init(projects: ["P"]), assign: [.init(code: "A")])
        let codes = [TimeCode(code: "A", name: "A")]
        let a22 = engine.result(for: DayKey("2026-12-22"), evidence: [call], rules: [rule], codes: codes, corrections: [])
        let a23 = engine.result(for: DayKey("2026-12-23"), evidence: [call], rules: [rule], codes: codes, corrections: [])
        XCTAssertEqual(a22.totals["A"], 600)
        XCTAssertEqual(a23.totals["A"], 600)
    }

    // MARK: Determinism and invariants

    func testShuffledInputsProduceIdenticalResults() {
        let cal = testCalendar()
        let engine = Engine(calendar: cal, workday: Defaults.workday)
        let day = "2026-12-22"
        let evidence: [Evidence] = [
            ev("f1", .appFocus, day, from: "08:30", to: "12:00", machine: "mac1", app: "com.apple.Xcode", calendar: cal),
            ev("f2", .appFocus, day, from: "08:30", to: "12:00", machine: "mac2", app: "com.apple.Safari", calendar: cal),
            ev("c1", .call, day, from: "09:00", to: "10:15", project: "P", calendar: cal),
            ev("j1", .journalMeeting, day, from: "10:00", to: "10:30", project: "Q", calendar: cal),
            ev("n1", .journalNote, day, from: "09:05", to: "09:20", project: "P", calendar: cal),
            ev("a1", .agentActivity, day, from: "09:00", to: "09:30", project: "P", calendar: cal),
            ev("t1", .callTail, day, from: "11:00", to: "11:10", project: "P", calendar: cal),
            ev("pl1", .plannedMeeting, day, from: "11:30", to: "12:00", project: "R", calendar: cal),
            ev("c2", .commit, day, from: "11:45", project: "R", machine: "mac1", calendar: cal),
            ev("c3", .commit, day, from: "09:05", project: "P", machine: "mac1", calendar: cal),
            ev("w1", .webVisit, day, from: "08:20", project: "S", machine: "mac1", calendar: cal),
            ev("w2", .webVisit, day, from: "08:22", project: "S", machine: "mac1", calendar: cal),
            ev("w3", .webVisit, day, from: "08:24", project: "S", machine: "mac1", calendar: cal),
        ]
        let rules = TestSetup.rules + [
            Rule(name: "Fallback", match: .init(projects: ["P"]),
                 when: .init(days: Weekday.allCases, from: "08:00", to: "18:00"),
                 assign: [.init(code: "INTERNAL", maxHoursPerDay: 1), .init(code: "PRESALES")],
                 leftover: .review, outsideWindow: .review)
        ]
        let codes = TestSetup.codes
        let corrections = [
            Correction(start: at(day, "09:30", calendar: cal), end: at(day, "09:40", calendar: cal), code: "ELM"),
            Correction(start: at(day, "11:10", calendar: cal), end: at(day, "11:20", calendar: cal), code: nil),
        ]
        let baseBlocks = engine.blocks(for: DayKey(day), evidence: evidence)
        let baseResult = engine.allocate(baseBlocks, day: DayKey(day), rules: rules, codes: codes, corrections: corrections)

        for seed in UInt64(1)...UInt64(10) {
            let shuffledEvidence = shuffled(evidence, seed: seed)
            let blocks = engine.blocks(for: DayKey(day), evidence: shuffledEvidence)
            XCTAssertEqual(blocks, baseBlocks)
            let shuffledBlocks = shuffled(baseBlocks, seed: seed &+ 99)
            let shuffledCorrections = shuffled(corrections, seed: seed &+ 199)
            let result = engine.allocate(shuffledBlocks, day: DayKey(day), rules: rules, codes: codes,
                                         corrections: shuffledCorrections)
            XCTAssertEqual(result, baseResult)
        }
    }

    func testSeededRandomDaysNeverOverlapAndKeepTotal() {
        let cal = testCalendar()
        let engine = Engine(calendar: cal, workday: Defaults.workday)
        let codes = [
            TimeCode(code: "A", name: "A", projects: ["P1", "P2"]),
            TimeCode(code: "B", name: "B", projects: ["P2"]),
            TimeCode(code: "C", name: "C", projects: ["P3"], active: false),
        ]
        let projects = ["P1", "P2", "P3", "P4", "repo:x", "Private"]
        var rng = SplitMix64(state: 0x5EED_1234_ABCD_0001)
        let base = at("2026-01-01", "00:00", calendar: cal)

        for i in 0..<300 {
            let dayDate = base.addingTimeInterval(Double(i * 86400) + Double(rng.int(0...400)) * 60)
            let dayKey = DayKey(dayDate, calendar: cal)
            guard let interval = dayKey.interval(calendar: cal) else { continue }
            let dayStart = interval.start
            let duration = interval.duration

            var evidence: [Evidence] = []
            let machines = ["mac1", "mac2"]
            // App focus on some days only, so some machines are uncovered.
            if rng.int(0...3) > 0 {
                for m in machines where rng.int(0...1) == 0 {
                    let count = rng.int(1...3)
                    for j in 0..<count {
                        let s = dayStart.addingTimeInterval(Double(rng.int(0...max(0, Int(duration / 300) - 1))) * 300)
                        let len = Double(rng.int(1...12) * 300)
                        evidence.append(Evidence(id: "af-\(i)-\(m)-\(j)", kind: .appFocus, start: s,
                                                 end: min(s.addingTimeInterval(len), interval.end),
                                                 project: nil, machine: m, app: "com.apple.Xcode"))
                    }
                }
            }
            let kinds: [Evidence.Kind] = [.commit, .prompt, .gitAction, .fileEdit, .fileShared, .webVisit,
                                          .journalMeeting, .journalNote, .call, .callTail, .plannedMeeting, .agentActivity]
            for j in 0..<rng.int(0...18) {
                let kind = rng.pick(kinds)
                let project = rng.int(0...4) == 0 ? nil : rng.pick(projects)
                let start = dayStart.addingTimeInterval(Double(rng.int(0...max(0, Int(duration / 60) - 1))) * 60)
                let end: Date
                switch kind {
                case .call, .journalMeeting, .callTail, .plannedMeeting, .journalNote, .agentActivity, .appFocus:
                    end = min(start.addingTimeInterval(Double(rng.int(5...90) * 60)), interval.end)
                default:
                    end = start
                }
                let machine = rng.pick(machines)
                evidence.append(Evidence(id: "e-\(i)-\(j)", kind: kind, start: start, end: end,
                                         project: project, machine: machine, app: kind == .appFocus ? "com.apple.X" : nil))
            }

            var rules: [Rule] = []
            for j in 0..<rng.int(0...3) {
                let match = [rng.pick(projects)]
                let maybeFrom = rng.int(0...2) == 0 ? nil : String(format: "%02d:00", rng.int(0...22))
                let toHour = maybeFrom == nil ? nil : max(1, min(23, (Int(maybeFrom!.prefix(2)) ?? 8) + rng.int(1...5)))
                let maybeTo = toHour.map { String(format: "%02d:00", $0) }
                let days = rng.int(0...2) == 0 ? Weekday.allCases : (rng.int(0...1) == 0 ? Weekday.workdays : [.mon, .wed, .fri, .sat])
                var steps: [Rule.Step] = []
                if rng.int(0...2) == 0 {
                    steps.append(.init(code: "A", maxHoursPerDay: Double(rng.int(1...4))))
                    if rng.int(0...1) == 0 { steps.append(.init(code: "B")) }
                } else {
                    steps.append(.init(code: rng.pick(["A", "B", "C"])))
                }
                let action: Rule.Action = rng.int(0...5) == 0 ? .exclude : .assign
                let leftovers: [Rule.Fallback] = [.review, .ignore, .nextRule]
                rules.append(Rule(name: "R\(j)", enabled: rng.int(0...4) != 0, action: action, match: .init(projects: match),
                                  when: .init(days: days, from: maybeFrom, to: maybeTo), assign: steps,
                                  leftover: rng.pick(leftovers), outsideWindow: rng.pick(leftovers)))
            }
            let corrections: [Correction] = (0..<rng.int(0...3)).map { j in
                let s = dayStart.addingTimeInterval(Double(rng.int(0...max(0, Int(duration / 300) - 1))) * 300)
                let e = min(s.addingTimeInterval(Double(rng.int(1...30) * 300)), interval.end)
                let code: String? = rng.int(0...2) == 0 ? nil : rng.pick(["A", "B"])
                return Correction(id: UUID(), start: s, end: e, code: code)
            }

            let blocks = engine.blocks(for: dayKey, evidence: evidence)
            let result = engine.allocate(blocks, day: dayKey, rules: rules, codes: codes, corrections: corrections)
            XCTAssertTrue(result.allocations.allSatisfy { $0.end > $0.start }, "iteration \(i)")
            assertNoOverlap(result.allocations)
            XCTAssertGreaterThanOrEqual(totalDuration(result.allocations), totalDuration(blocks) - 0.001, "iteration \(i)")
            XCTAssertLessThanOrEqual(totalDuration(result.allocations), duration + 0.001, "iteration \(i)")
            XCTAssertTrue(result.allocations.allSatisfy { $0.start >= dayStart && $0.end <= interval.end }, "iteration \(i)")
            XCTAssertTrue(result.allocations.allSatisfy { $0.status != .assigned || $0.code != nil }, "iteration \(i)")
        }
    }

    // MARK: Validator and describer

    func testRuleValidator() {
        let codes = TestSetup.codes
        let projects = ["paper-boat", "ORCH", "Private"]

        let valid = TestSetup.rules[0]
        XCTAssertEqual(RuleValidator.problems(in: valid, codes: codes, projects: projects), [])

        let unknown = Rule(name: "U", match: .init(projects: ["nope"]), assign: [.init(code: "NOPE")])
        let unknownProblems = RuleValidator.problems(in: unknown, codes: codes, projects: projects)
        XCTAssertEqual(unknownProblems.count, 2)
        XCTAssertTrue(unknownProblems.contains { $0.contains("NOPE") })
        XCTAssertTrue(unknownProblems.contains { $0.contains("nope") })

        let badTimes = Rule(name: "T", match: .init(projects: ["ORCH"]),
                            when: .init(days: Weekday.workdays, from: "25:00", to: "12:60"),
                            assign: [.init(code: "ORCH")])
        let badTimeProblems = RuleValidator.problems(in: badTimes, codes: codes, projects: projects)
        XCTAssertEqual(badTimeProblems.count, 2)
        XCTAssertTrue(badTimeProblems.allSatisfy { $0.lowercased().contains("time") })

        let reversed = Rule(name: "Rev", match: .init(projects: ["ORCH"]),
                            when: .init(days: Weekday.workdays, from: "18:00", to: "08:00"),
                            assign: [.init(code: "ORCH")])
        let reversedProblems = RuleValidator.problems(in: reversed, codes: codes, projects: projects)
        XCTAssertEqual(reversedProblems.count, 1)
        XCTAssertTrue(reversedProblems[0].lowercased().contains("before"))

        let equalTimes = Rule(name: "Eq", match: .init(projects: ["ORCH"]),
                              when: .init(days: Weekday.workdays, from: "08:00", to: "08:00"),
                              assign: [.init(code: "ORCH")])
        XCTAssertEqual(RuleValidator.problems(in: equalTimes, codes: codes, projects: projects).count, 1)

        let noDays = Rule(name: "D", match: .init(projects: ["ORCH"]),
                          when: .init(days: []), assign: [.init(code: "ORCH")])
        let noDayProblems = RuleValidator.problems(in: noDays, codes: codes, projects: projects)
        XCTAssertEqual(noDayProblems.count, 1)
        XCTAssertTrue(noDayProblems[0].lowercased().contains("days"))

        let caps = Rule(name: "C", match: .init(projects: ["ORCH"]),
                        assign: [.init(code: "ORCH", maxHoursPerDay: 0),
                                 .init(code: "LARK", maxHoursPerDay: 25),
                                 .init(code: "ELM", maxHoursPerDay: 24)])
        let capProblems = RuleValidator.problems(in: caps, codes: codes, projects: projects)
        XCTAssertEqual(capProblems.count, 2)
        XCTAssertTrue(capProblems.allSatisfy { $0.lowercased().contains("cap") })

        let afterUncapped = Rule(name: "After", match: .init(projects: ["ORCH"]),
                                 assign: [.init(code: "ORCH"), .init(code: "LARK", maxHoursPerDay: 1)])
        let afterProblems = RuleValidator.problems(in: afterUncapped, codes: codes, projects: projects)
        XCTAssertEqual(afterProblems.count, 1)
        XCTAssertTrue(afterProblems[0].lowercased().contains("uncapped"))

        let noSteps = Rule(name: "Empty", match: .init(projects: ["ORCH"]), assign: [])
        let emptyProblems = RuleValidator.problems(in: noSteps, codes: codes, projects: projects)
        XCTAssertEqual(emptyProblems.count, 1)
        XCTAssertTrue(emptyProblems[0].lowercased().contains("no steps"))

        let excludeNoSteps = Rule(name: "Ex", action: .exclude, match: .init(projects: ["ORCH"]), assign: [])
        XCTAssertEqual(RuleValidator.problems(in: excludeNoSteps, codes: codes, projects: projects), [])
    }

    func testRuleDescriber() {
        let sentence = RuleDescriber.sentence(for: TestSetup.rules[0], codes: TestSetup.codes)
        XCTAssertEqual(sentence, "Paper-boat on weekdays, 8:00 AM–6:00 PM: first 2 h to Orchard Health, then the rest to Business development / pre-sales. Other times aren't counted.")

        let exclude = Rule(name: "Personal", action: .exclude, match: .init(projects: ["Private"]))
        let excludeSentence = RuleDescriber.sentence(for: exclude, codes: TestSetup.codes)
        XCTAssertTrue(excludeSentence.contains("Private"))
        XCTAssertTrue(excludeSentence.lowercased().contains("not counted"))

        let reviewed = Rule(name: "Review", match: .init(projects: ["paper-boat"]),
                            when: .init(days: Weekday.workdays, from: "13:05", to: "17:00"),
                            assign: [.init(code: "ORCH", maxHoursPerDay: 1.5)],
                            leftover: .review, outsideWindow: .review)
        let reviewedSentence = RuleDescriber.sentence(for: reviewed, codes: TestSetup.codes)
        XCTAssertTrue(reviewedSentence.contains("1:05 PM–5:00 PM"))
        XCTAssertTrue(reviewedSentence.contains("first 1.5 h to Orchard Health"))
        XCTAssertTrue(reviewedSentence.contains("anything more needs review"))
        XCTAssertTrue(reviewedSentence.contains("Other times need review."))
    }

    /// Agents commit on a Mac nobody used that day. Its usage records say so, so nothing counts.
    func testCommitsOnAnUnusedMacWithUsageRecordsDoNotCount() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let day = DayKey("2026-12-22")
        let span = try XCTUnwrap(day.interval(calendar: calendar))
        let commit = Evidence(id: "c", kind: .commit, start: span.start.addingTimeInterval(10 * 3600),
                              project: "paper-boat", machine: "A")
        let marker = Evidence(id: "m", kind: .appFocus, start: span.start, end: span.end, project: nil,
                              machine: "A", app: Evidence.usageRecorded)
        let engine = Engine(calendar: calendar, workday: Defaults.workday)
        XCTAssertFalse(engine.blocks(for: day, evidence: [commit]).isEmpty)
        XCTAssertTrue(engine.blocks(for: day, evidence: [commit, marker]).isEmpty)
    }

    /// A fetched commit was made on the other Mac, so presence there vouches for it.
    func testCommitMadeElsewhereNeedsPresenceOnAnyMac() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let day = DayKey("2026-12-22")
        let span = try XCTUnwrap(day.interval(calendar: calendar))
        func at(_ hour: Double) -> Date { span.start.addingTimeInterval(hour * 3600) }
        let evidence = [
            Evidence(id: "m", kind: .appFocus, start: span.start, end: span.end, project: nil, machine: "A", app: Evidence.usageRecorded),
            Evidence(id: "f", kind: .appFocus, start: at(10), end: at(11), project: nil, machine: "B", app: "x"),
            Evidence(id: "day", kind: .commit, start: at(10.5), project: "paper-boat", machine: Evidence.elsewhere),
            Evidence(id: "night", kind: .commit, start: at(3), project: "paper-boat", machine: Evidence.elsewhere),
        ]
        let blocks = Engine(calendar: calendar, workday: Defaults.workday).blocks(for: day, evidence: evidence).filter { $0.project != nil }
        XCTAssertEqual(blocks.flatMap(\.evidenceIDs), ["day"])
        XCTAssertEqual(blocks.first?.confidence, .medium)
    }

    /// Personal time at the Mac in the evening must not ask for review; an unknown meeting must.
    func testUnexplainedTimeAsksForReviewOnlyInWorkingHours() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/New_York"))
        let day = DayKey("2026-12-22")
        let span = try XCTUnwrap(day.interval(calendar: calendar))
        func at(_ hour: Double) -> Date { span.start.addingTimeInterval(hour * 3600) }
        let evidence = [
            Evidence(id: "f", kind: .appFocus, start: at(17), end: at(20), project: nil, machine: "A", app: "x"),
            Evidence(id: "c", kind: .call, start: at(21), end: at(22), project: nil, machine: "A"),
        ]
        let result = Engine(calendar: calendar, workday: Defaults.workday).result(for: day, evidence: evidence, rules: [], codes: [], corrections: [])
        let review = result.allocations.filter { $0.status == .review }
        XCTAssertEqual(review.map(\.reason), ["At Mac", "Call"])
        XCTAssertEqual(review.first?.end, at(18))
        XCTAssertEqual(result.allocations.filter { $0.status == .ignored }.map(\.decidedBy), ["Outside working hours"])
    }
}
