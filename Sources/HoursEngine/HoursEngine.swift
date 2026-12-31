import Foundation
import HoursCore

public enum HoursEngineModule {}

/// Hours-from-evidence engine. Pure functions: no files, clock or randomness.
public struct Engine: Sendable {
    private let calendar: Calendar
    private let workday: Rule.Window

    public init(calendar: Calendar, workday: Rule.Window) {
        self.calendar = calendar
        self.workday = workday
    }

    // MARK: - Blocks

    public func blocks(for day: DayKey, evidence: [Evidence]) -> [WorkBlock] {
        guard let interval = day.interval(calendar: calendar) else { return [] }
        let dayStart = interval.start
        let dayEnd = interval.end
        let slotCount = Int(dayEnd.timeIntervalSince(dayStart) / slotSeconds)
        guard slotCount > 0 else { return [] }

        let sortedEvidence = canonicalEvidence(evidence)
        let relevant = sortedEvidence.filter { evidenceRelevant($0, dayStart: dayStart, dayEnd: dayEnd) }

        // Presence from app focus, stretched 10 minutes each way.
        var presenceByMachine: [String: Set<Int>] = [:]
        var presenceSlots = Set<Int>()
        var presenceIDsBySlot: [Int: Set<String>] = [:]
        var coveredMachines = Set<String>()

        for item in relevant where item.kind == .appFocus {
            if overlapsDay(item, dayStart, dayEnd) {
                coveredMachines.insert(item.machine)
            }
            guard item.app != "com.apple.loginwindow", item.app != Evidence.usageRecorded else { continue }
            let start = item.start.addingTimeInterval(-presenceStretch)
            let end = item.end.addingTimeInterval(presenceStretch)
            for slot in slotRange(for: start, end, dayStart: dayStart, dayEnd: dayEnd, slotCount: slotCount) {
                presenceByMachine[item.machine, default: []].insert(slot)
                presenceSlots.insert(slot)
                presenceIDsBySlot[slot, default: []].insert(item.id)
            }
        }

        // Calls, journal meetings and tails as slot lists.
        var calls: [(project: String, start: Date, end: Date, id: String)] = []
        var journalMeetingsBySlot: [Int: [(project: String, id: String)]] = [:]
        var tailsBySlot: [Int: [(project: String, id: String)]] = [:]
        var plannedBySlot: [Int: [(project: String, id: String)]] = [:]
        var agentActivity: [(project: String, start: Date, end: Date)] = []
        var journalNotes: [(project: String, start: Date, end: Date)] = []
        var activitySignsByProject: [String: [ActivitySign]] = [:]

        for item in relevant {
            // A meeting counts even when its project is unknown; "" stands for that until the end.
            let isMeeting = item.kind == .call || item.kind == .journalMeeting
            guard let project = item.project ?? (isMeeting ? "" : nil), isMeeting || !project.isEmpty else { continue }
            switch item.kind {
            case .call:
                calls.append((project, item.start, item.end, item.id))
            case .journalMeeting:
                for slot in slotRange(for: item.start, item.end, dayStart: dayStart, dayEnd: dayEnd, slotCount: slotCount) {
                    journalMeetingsBySlot[slot, default: []].append((project, item.id))
                }
            case .callTail:
                for slot in slotRange(for: item.start, item.end, dayStart: dayStart, dayEnd: dayEnd, slotCount: slotCount) {
                    tailsBySlot[slot, default: []].append((project, item.id))
                }
            case .plannedMeeting:
                for slot in slotRange(for: item.start, item.end, dayStart: dayStart, dayEnd: dayEnd, slotCount: slotCount) {
                    plannedBySlot[slot, default: []].append((project, item.id))
                }
            case .agentActivity:
                agentActivity.append((project, item.start, item.end))
            case .journalNote:
                journalNotes.append((project, item.start, item.end))
            case .commit, .gitAction, .prompt, .fileEdit, .fileShared, .webVisit:
                let signTime = max(item.start, dayStart)
                guard signTime < dayEnd else { continue }
                let slot = slotIndex(for: signTime, dayStart: dayStart, slotCount: slotCount)
                // Synced files and commits made elsewhere may come from any Mac.
                let anyMac = item.kind == .fileEdit || item.kind == .fileShared || item.machine == Evidence.elsewhere
                var accepted = false
                var capped = false
                if anyMac {
                    if coveredMachines.isEmpty {
                        accepted = true
                        capped = true
                    } else if presenceSlots.contains(slot) {
                        accepted = true
                        capped = !coveredMachines.contains(item.machine)
                    }
                } else if coveredMachines.contains(item.machine) {
                    if presenceByMachine[item.machine]?.contains(slot) ?? false {
                        accepted = true
                    }
                } else {
                    accepted = true
                    capped = true
                }
                if accepted {
                    activitySignsByProject[project, default: []].append(
                        ActivitySign(time: signTime, kind: item.kind, id: item.id, capped: capped)
                    )
                }
            case .appFocus:
                break
            }
        }

        // Build activity runs per project, deterministically.
        var activityCandidates: [Int: [ActivityCandidate]] = [:]
        for project in activitySignsByProject.keys.sorted() {
            let signs = activitySignsByProject[project, default: []].sorted {
                if $0.time != $1.time { return $0.time < $1.time }
                if $0.kind.rawValue != $1.kind.rawValue { return $0.kind.rawValue < $1.kind.rawValue }
                return $0.id < $1.id
            }
            var run: [ActivitySign] = []
            var lastTime: Date?
            func finishRun(_ signs: [ActivitySign]) {
                guard let candidate = makeActivityRun(project: project, signs: signs,
                                                      dayStart: dayStart, slotCount: slotCount) else { return }
                for slot in candidate.firstSlot...candidate.lastSlot {
                    let slotStart = dayStart.addingTimeInterval(Double(slot) * slotSeconds)
                    let distance = signs.map { abs($0.time.timeIntervalSince(slotStart)) }.min() ?? 0
                    let choice = ActivityCandidate(project: project, tier: candidate.tier,
                                                   distance: distance, confidence: candidate.confidence,
                                                   reason: candidate.reason, evidenceIDs: candidate.evidenceIDs)
                    activityCandidates[slot, default: []].append(choice)
                }
            }
            for sign in signs {
                if let previous = lastTime, sign.time.timeIntervalSince(previous) > activityGap {
                    finishRun(run)
                    run = []
                }
                run.append(sign)
                lastTime = sign.time
            }
            if !run.isEmpty { finishRun(run) }
        }

        // Choose one thing per slot.
        var choices = [SlotChoice?](repeating: nil, count: slotCount)
        for slot in 0..<slotCount {
            let slotStart = dayStart.addingTimeInterval(Double(slot) * slotSeconds)
            let hour = calendar.dateInterval(of: .hour, for: slotStart)
                ?? DateInterval(start: slotStart, duration: 3600)

            // 1. Calls.
            let coveringCalls = calls.filter { call in
                slotRange(for: call.start, call.end, dayStart: dayStart, dayEnd: dayEnd, slotCount: slotCount).contains(slot)
            }
            if !coveringCalls.isEmpty {
                var scoreByProject: [String: TimeInterval] = [:]
                for call in coveringCalls {
                    let overlapStart = max(call.start, hour.start)
                    let overlapEnd = min(call.end, hour.end)
                    let overlap = max(0, overlapEnd.timeIntervalSince(overlapStart))
                    scoreByProject[call.project, default: 0] += overlap
                }
                let winner = scoreByProject.keys.sorted { a, b in
                    let sa = scoreByProject[a] ?? 0
                    let sb = scoreByProject[b] ?? 0
                    if sa != sb { return sa > sb }
                    return a < b
                }.first
                if let winner {
                    let ids = Set(coveringCalls.filter { $0.project == winner }.map(\.id)).sorted()
                    choices[slot] = SlotChoice(project: winner, confidence: .high, reason: "Call", evidenceIDs: ids)
                    continue
                }
            }

            // 2. Journal meetings.
            if let meetings = journalMeetingsBySlot[slot], let winner = meetings.map(\.project).sorted().first {
                let ids = Set(meetings.filter { $0.project == winner }.map(\.id)).sorted()
                choices[slot] = SlotChoice(project: winner, confidence: .medium,
                                           reason: "Journal meeting", evidenceIDs: ids)
                continue
            }

            // 3. Activity.
            if let candidates = activityCandidates[slot], !candidates.isEmpty {
                let winner = candidates.sorted { a, b in
                    if a.tier != b.tier { return a.tier > b.tier }
                    if a.distance != b.distance { return a.distance < b.distance }
                    if a.project != b.project { return a.project < b.project }
                    if a.reason != b.reason { return a.reason < b.reason }
                    return a.evidenceIDs.lexicographicallyPrecedes(b.evidenceIDs)
                }.first
                if let winner {
                    choices[slot] = SlotChoice(project: winner.project, confidence: winner.confidence,
                                               reason: winner.reason, evidenceIDs: winner.evidenceIDs)
                    continue
                }
            }

            // 4. Call tails, only when the user was present.
            if presenceSlots.contains(slot), let tails = tailsBySlot[slot],
               let winner = tails.map(\.project).sorted().first {
                let ids = Set(tails.filter { $0.project == winner }.map(\.id)).sorted()
                choices[slot] = SlotChoice(project: winner, confidence: .low,
                                           reason: "Recording tail", evidenceIDs: ids)
                continue
            }

            // 5. Planned meetings, only when the user was present.
            if presenceSlots.contains(slot), let planned = plannedBySlot[slot],
               let winner = planned.map(\.project).sorted().first {
                let ids = Set(planned.filter { $0.project == winner }.map(\.id)).sorted()
                choices[slot] = SlotChoice(project: winner, confidence: .low,
                                           reason: "Planned meeting", evidenceIDs: ids)
                continue
            }

            // 6. Present with nothing else.
            if presenceSlots.contains(slot) {
                let ids = (presenceIDsBySlot[slot] ?? []).sorted()
                choices[slot] = SlotChoice(project: nil, confidence: .low, reason: unexplained, evidenceIDs: ids)
            }
        }

        // Merge adjacent slots into blocks.
        var blocks: [WorkBlock] = []
        var slot = 0
        while slot < slotCount {
            guard let choice = choices[slot] else {
                slot += 1
                continue
            }
            let start = dayStart.addingTimeInterval(Double(slot) * slotSeconds)
            var endSlot = slot
            var ids = Set(choice.evidenceIDs)
            while endSlot + 1 < slotCount, let next = choices[endSlot + 1],
                  next.project == choice.project, next.confidence == choice.confidence,
                  next.reason == choice.reason {
                endSlot += 1
                ids.formUnion(next.evidenceIDs)
            }
            let end = dayStart.addingTimeInterval(Double(endSlot + 1) * slotSeconds)
            blocks.append(WorkBlock(start: start, end: end, project: choice.project == "" ? nil : choice.project,
                                    confidence: choice.confidence, reason: choice.reason,
                                    evidenceIDs: ids.sorted()))
            slot = endSlot + 1
        }

        // Journal notes raise the confidence of an overlapping same-project block by one level.
        for index in blocks.indices {
            guard let project = blocks[index].project else { continue }
            let noteOverlaps = journalNotes.contains { note in
                note.project == project && overlaps(note.start, note.end, blocks[index].start, blocks[index].end)
            }
            if noteOverlaps {
                blocks[index].confidence = raised(blocks[index].confidence)
            }
            let agentOverlaps = agentActivity.contains { agent in
                agent.project == project && overlaps(agent.start, agent.end, blocks[index].start, blocks[index].end)
            }
            if agentOverlaps {
                blocks[index].reason += "; agent activity"
            }
        }

        return blocks
    }

    // MARK: - Allocation

    public func allocate(_ blocks: [WorkBlock], day: DayKey, rules: [Rule], codes: [TimeCode],
                         corrections: [Correction]) -> DayResult {
        let sortedBlocks = blocks.sorted(by: blockLess)
        let sortedCorrections = corrections.sorted(by: correctionLess)
        var allocator = Allocator(calendar: calendar, workday: workday, rules: rules, codes: codes)
        var allocations: [Allocation] = []

        for block in sortedBlocks where block.end > block.start {
            let pieces = splitByCorrections(block: block, corrections: sortedCorrections)
            for piece in pieces {
                if let correction = piece.correction {
                    let status: Allocation.Status = correction.code == nil ? .ignored : .assigned
                    allocations.append(Allocation(
                        start: piece.start, end: piece.end, project: block.project, code: correction.code,
                        status: status, confidence: block.confidence, ruleID: nil,
                        decidedBy: "Corrected by you", reason: block.reason, evidenceIDs: block.evidenceIDs
                    ))
                } else {
                    allocations.append(contentsOf: allocator.applyRules(
                        start: piece.start, end: piece.end, block: block, startIndex: 0
                    ))
                }
            }
        }

        // A correction with a code also covers time outside every block: time the app missed.
        if let dayInterval = day.interval(calendar: calendar) {
            for gap in emptyGaps(in: sortedBlocks, within: dayInterval) {
                for piece in splitRange(start: gap.start, end: gap.end, corrections: sortedCorrections) {
                    guard let code = piece.correction?.code, piece.start < piece.end else { continue }
                    allocations.append(Allocation(
                        start: piece.start, end: piece.end, project: nil, code: code,
                        status: .assigned, confidence: .high, ruleID: nil,
                        decidedBy: "Added by you", reason: "Added by you", evidenceIDs: []
                    ))
                }
            }
        }

        allocations.sort(by: allocationLess)
        return DayResult(day: day, allocations: allocations, confirmedAt: nil)
    }

    public func result(for day: DayKey, evidence: [Evidence], rules: [Rule], codes: [TimeCode],
                       corrections: [Correction]) -> DayResult {
        let dayBlocks = blocks(for: day, evidence: evidence)
        return allocate(dayBlocks, day: day, rules: rules, codes: codes, corrections: corrections)
    }

    // MARK: - Block helpers

    private func canonicalEvidence(_ evidence: [Evidence]) -> [Evidence] {
        let sorted = evidence.sorted { a, b in
            if a.start != b.start { return a.start < b.start }
            if a.end != b.end { return a.end < b.end }
            if a.kind.rawValue != b.kind.rawValue { return a.kind.rawValue < b.kind.rawValue }
            if a.id != b.id { return a.id < b.id }
            if (a.project ?? "") != (b.project ?? "") { return (a.project ?? "") < (b.project ?? "") }
            if a.machine != b.machine { return a.machine < b.machine }
            return (a.app ?? "") < (b.app ?? "")
        }
        var seen = Set<String>()
        var result: [Evidence] = []
        for item in sorted where seen.insert(item.id).inserted {
            result.append(item)
        }
        return result
    }

    private func evidenceRelevant(_ item: Evidence, dayStart: Date, dayEnd: Date) -> Bool {
        if item.kind == .appFocus {
            let start = item.start.addingTimeInterval(-presenceStretch)
            let end = item.end.addingTimeInterval(presenceStretch)
            return start < dayEnd && end > dayStart
        }
        return overlaps(item.start, item.end, dayStart, dayEnd)
    }

    private func overlapsDay(_ item: Evidence, _ dayStart: Date, _ dayEnd: Date) -> Bool {
        overlaps(item.start, item.end, dayStart, dayEnd)
    }

    private func overlaps(_ start: Date, _ end: Date, _ lower: Date, _ upper: Date) -> Bool {
        if start == end {
            return start >= lower && start < upper
        }
        return start < upper && end > lower
    }

    private func slotIndex(for date: Date, dayStart: Date, slotCount: Int) -> Int {
        let raw = Int(floor(date.timeIntervalSince(dayStart) / slotSeconds))
        return max(0, min(slotCount - 1, raw))
    }

    private func slotRange(for start: Date, _ end: Date, dayStart: Date, dayEnd: Date, slotCount: Int) -> Range<Int> {
        guard end > start, start < dayEnd, end > dayStart else { return 0..<0 }
        let rawLo = Int(floor(start.timeIntervalSince(dayStart) / slotSeconds))
        let rawHi = Int(ceil(end.timeIntervalSince(dayStart) / slotSeconds))
        let lo = max(0, rawLo)
        let hi = min(slotCount, rawHi)
        return lo < hi ? lo..<hi : 0..<0
    }

    private func makeActivityRun(project: String, signs: [ActivitySign], dayStart: Date,
                                 slotCount: Int) -> ActivityRun? {
        guard let first = signs.first, let last = signs.last else { return nil }
        var kinds = Set<Evidence.Kind>()
        for sign in signs { kinds.insert(sign.kind) }
        let weak: Set<Evidence.Kind> = [.webVisit, .fileShared]
        let onlyWeak = kinds.isSubset(of: weak)
        if onlyWeak && signs.count < 3 { return nil }

        var confidence: Confidence
        if onlyWeak {
            confidence = .low
        } else if kinds.count >= 2 {
            confidence = .high
        } else {
            confidence = .medium
        }
        if signs.contains(where: \.capped), confidence > .medium {
            confidence = .medium
        }

        let tier: Int
        if kinds.contains(.commit) || kinds.contains(.prompt) {
            tier = 3
        } else if kinds.contains(.fileEdit) {
            tier = 2
        } else if kinds.contains(.gitAction) {
            tier = 1
        } else {
            tier = 0
        }

        let firstSign = first.time.addingTimeInterval(-activityLead)
        let firstSlot = max(0, Int(floor(firstSign.timeIntervalSince(dayStart) / slotSeconds)))
        let lastSlot = max(firstSlot, min(slotCount - 1, Int(floor(last.time.timeIntervalSince(dayStart) / slotSeconds))))
        guard firstSlot <= lastSlot, firstSlot < slotCount else { return nil }

        let reason = activityReason(signs)
        let ids = Set(signs.map(\.id)).sorted()
        return ActivityRun(tier: tier, confidence: confidence, reason: reason, evidenceIDs: ids,
                           firstSlot: firstSlot, lastSlot: lastSlot)
    }

    private func activityReason(_ signs: [ActivitySign]) -> String {
        let order: [(Evidence.Kind, String, String)] = [
            (.commit, "commit", "commits"),
            (.prompt, "prompt", "prompts"),
            (.fileEdit, "file edit", "file edits"),
            (.gitAction, "git action", "git actions"),
            (.fileShared, "shared file", "shared files"),
            (.webVisit, "visit", "visits"),
        ]
        var parts: [String] = []
        for (kind, singular, plural) in order {
            let count = signs.filter { $0.kind == kind }.count
            if count > 0 {
                parts.append("\(count) \(count == 1 ? singular : plural)")
            }
        }
        return parts.joined(separator: ", ")
    }

    private func raised(_ confidence: Confidence) -> Confidence {
        switch confidence {
        case .low: return .medium
        case .medium: return .high
        case .high: return .high
        }
    }

    private func blockLess(_ a: WorkBlock, _ b: WorkBlock) -> Bool {
        if a.start != b.start { return a.start < b.start }
        if a.end != b.end { return a.end < b.end }
        if (a.project ?? "") != (b.project ?? "") { return (a.project ?? "") < (b.project ?? "") }
        if a.confidence.rawValue != b.confidence.rawValue { return a.confidence.rawValue < b.confidence.rawValue }
        if a.reason != b.reason { return a.reason < b.reason }
        return a.evidenceIDs.joined(separator: "\u{1F}") < b.evidenceIDs.joined(separator: "\u{1F}")
    }

    private func correctionLess(_ a: Correction, _ b: Correction) -> Bool {
        if a.start != b.start { return a.start < b.start }
        if a.end != b.end { return a.end < b.end }
        if (a.code ?? "") != (b.code ?? "") { return (a.code ?? "") < (b.code ?? "") }
        return a.id.uuidString < b.id.uuidString
    }

    private func splitByCorrections(block: WorkBlock, corrections: [Correction]) -> [(start: Date, end: Date, correction: Correction?)] {
        splitRange(start: block.start, end: block.end, corrections: corrections)
    }

    private func splitRange(start: Date, end: Date, corrections: [Correction]) -> [(start: Date, end: Date, correction: Correction?)] {
        var bounds: [Date] = [start, end]
        for correction in corrections where correction.end > correction.start {
            let a = max(correction.start, start)
            let b = min(correction.end, end)
            if a < b {
                bounds.append(a)
                bounds.append(b)
            }
        }
        bounds.sort()
        var unique: [Date] = []
        for date in bounds where unique.last != date {
            unique.append(date)
        }
        var pieces: [(Date, Date, Correction?)] = []
        for index in 0..<max(0, unique.count - 1) {
            let a = unique[index]
            let b = unique[index + 1]
            guard a < b else { continue }
            let covering = corrections.filter { $0.start <= a && $0.end >= b && $0.end > $0.start }
            pieces.append((a, b, covering.last))
        }
        return pieces
    }

    /// Parts of the day not covered by any block, in order.
    private func emptyGaps(in blocks: [WorkBlock], within dayInterval: DateInterval) -> [(start: Date, end: Date)] {
        var covered: [(start: Date, end: Date)] = []
        for block in blocks where block.end > block.start {
            let a = max(block.start, dayInterval.start)
            let b = min(block.end, dayInterval.end)
            if a < b { covered.append((a, b)) }
        }
        covered.sort { $0.start < $1.start }
        var merged: [(start: Date, end: Date)] = []
        for span in covered {
            if let last = merged.last, span.start <= last.end {
                merged[merged.count - 1].end = max(last.end, span.end)
            } else {
                merged.append(span)
            }
        }
        var gaps: [(start: Date, end: Date)] = []
        var cursor = dayInterval.start
        for span in merged {
            if cursor < span.start { gaps.append((cursor, span.start)) }
            cursor = max(cursor, span.end)
        }
        if cursor < dayInterval.end { gaps.append((cursor, dayInterval.end)) }
        return gaps
    }

    private func allocationLess(_ a: Allocation, _ b: Allocation) -> Bool {
        if a.start != b.start { return a.start < b.start }
        if a.end != b.end { return a.end < b.end }
        if (a.code ?? "") != (b.code ?? "") { return (a.code ?? "") < (b.code ?? "") }
        if a.status.rawValue != b.status.rawValue { return a.status.rawValue < b.status.rawValue }
        if (a.project ?? "") != (b.project ?? "") { return (a.project ?? "") < (b.project ?? "") }
        if a.decidedBy != b.decidedBy { return a.decidedBy < b.decidedBy }
        return a.reason < b.reason
    }
}

// MARK: - Private value types

private let slotSeconds: TimeInterval = 5 * 60
/// Reason for time at a Mac with no sign of what it was for.
private let unexplained = "At Mac"
private let activityGap: TimeInterval = 30 * 60
private let activityLead: TimeInterval = 15 * 60
private let presenceStretch: TimeInterval = 10 * 60

private struct ActivitySign {
    let time: Date
    let kind: Evidence.Kind
    let id: String
    let capped: Bool
}

private struct ActivityRun {
    let tier: Int
    let confidence: Confidence
    let reason: String
    let evidenceIDs: [String]
    let firstSlot: Int
    let lastSlot: Int
}

private struct ActivityCandidate {
    let project: String
    let tier: Int
    let distance: TimeInterval
    let confidence: Confidence
    let reason: String
    let evidenceIDs: [String]
}

private struct SlotChoice {
    let project: String?
    let confidence: Confidence
    let reason: String
    let evidenceIDs: [String]
}

private struct RuleCapKey: Hashable {
    let ruleID: UUID
    let code: String
}

private struct Allocator {
    let calendar: Calendar
    let workday: Rule.Window
    let rules: [Rule]
    let codes: [TimeCode]
    var used: [RuleCapKey: TimeInterval] = [:]

    mutating func applyRules(start: Date, end: Date, block: WorkBlock, startIndex: Int) -> [Allocation] {
        guard start < end else { return [] }
        guard let project = block.project else {
            guard block.reason.hasPrefix(unexplained) else {
                return [defaultAllocation(start: start, end: end, block: block)]
            }
            return splitByWindow(workday, start: start, end: end).map { piece in
                var allocation = defaultAllocation(start: piece.start, end: piece.end, block: block)
                if !piece.inside {
                    allocation.status = .ignored
                    allocation.decidedBy = "Outside working hours"
                }
                return allocation
            }
        }
        var index = startIndex
        while index < rules.count {
            let rule = rules[index]
            if rule.enabled && rule.match.projects.contains(project) { break }
            index += 1
        }
        guard index < rules.count else {
            return [defaultAllocation(start: start, end: end, block: block)]
        }
        let rule = rules[index]
        let pieces = splitByWindow(rule.when, start: start, end: end)
        var result: [Allocation] = []
        for piece in pieces {
            if piece.inside {
                switch rule.action {
                case .exclude:
                    result.append(makeAllocation(start: piece.start, end: piece.end, block: block,
                                                 code: nil, status: .ignored, rule: rule))
                case .assign:
                    result.append(contentsOf: applyAssign(rule: rule, ruleIndex: index,
                                                          start: piece.start, end: piece.end, block: block))
                }
            } else {
                switch rule.outsideWindow {
                case .nextRule:
                    result.append(contentsOf: applyRules(start: piece.start, end: piece.end,
                                                         block: block, startIndex: index + 1))
                case .ignore:
                    result.append(makeAllocation(start: piece.start, end: piece.end, block: block,
                                                 code: nil, status: .ignored, rule: rule))
                case .review:
                    result.append(makeAllocation(start: piece.start, end: piece.end, block: block,
                                                 code: nil, status: .review, rule: rule))
                }
            }
        }
        return result
    }

    private mutating func applyAssign(rule: Rule, ruleIndex: Int, start: Date, end: Date,
                                      block: WorkBlock) -> [Allocation] {
        var cursor = start
        var result: [Allocation] = []
        for step in rule.assign {
            guard cursor < end else { break }
            let remaining = end.timeIntervalSince(cursor)
            let active = codes.contains { $0.code == step.code && $0.active }
            if let capHours = step.maxHoursPerDay {
                let cap = (capHours.isFinite ? max(0, capHours) : 0) * 3600
                let key = RuleCapKey(ruleID: rule.id, code: step.code)
                let usedTime = used[key] ?? 0
                let available = max(0, cap - usedTime)
                let take = min(remaining, available)
                if take > 0 {
                    let chunkEnd = cursor.addingTimeInterval(take)
                    if active {
                        result.append(makeAllocation(start: cursor, end: chunkEnd, block: block,
                                                     code: step.code, status: .assigned, rule: rule))
                    } else {
                        result.append(makeAllocation(start: cursor, end: chunkEnd, block: block,
                                                     code: nil, status: .review, rule: rule))
                    }
                    used[key] = usedTime + take
                    cursor = chunkEnd
                }
            } else {
                if active {
                    result.append(makeAllocation(start: cursor, end: end, block: block,
                                                 code: step.code, status: .assigned, rule: rule))
                } else {
                    result.append(makeAllocation(start: cursor, end: end, block: block,
                                                 code: nil, status: .review, rule: rule))
                }
                cursor = end
                break
            }
        }
        if cursor < end {
            switch rule.leftover {
            case .nextRule:
                result.append(contentsOf: applyRules(start: cursor, end: end, block: block, startIndex: ruleIndex + 1))
            case .ignore:
                result.append(makeAllocation(start: cursor, end: end, block: block,
                                             code: nil, status: .ignored, rule: rule))
            case .review:
                result.append(makeAllocation(start: cursor, end: end, block: block,
                                             code: nil, status: .review, rule: rule))
            }
        }
        return result
    }

    private func makeAllocation(start: Date, end: Date, block: WorkBlock, code: String?,
                                status: Allocation.Status, rule: Rule) -> Allocation {
        Allocation(start: start, end: end, project: block.project, code: code, status: status,
                   confidence: block.confidence, ruleID: rule.id, decidedBy: rule.name,
                   reason: block.reason, evidenceIDs: block.evidenceIDs)
    }

    private func defaultAllocation(start: Date, end: Date, block: WorkBlock) -> Allocation {
        if let project = block.project,
           let code = codes.first(where: { $0.active && $0.projects.contains(project) }) {
            return Allocation(start: start, end: end, project: project, code: code.code,
                              status: .assigned, confidence: block.confidence, ruleID: nil,
                              decidedBy: "Default for \(code.code)", reason: block.reason,
                              evidenceIDs: block.evidenceIDs)
        }
        let status: Allocation.Status
        if let project = block.project, project.hasPrefix("repo:") || project == "Private" {
            status = .ignored
        } else {
            status = .review
        }
        return Allocation(start: start, end: end, project: block.project, code: nil, status: status,
                          confidence: block.confidence, ruleID: nil, decidedBy: "No rule or code",
                          reason: block.reason, evidenceIDs: block.evidenceIDs)
    }

    private func splitByWindow(_ window: Rule.Window, start: Date, end: Date) -> [(start: Date, end: Date, inside: Bool)] {
        let fromMinute = TimeText.minutes(window.from) ?? 0
        let toMinute = TimeText.minutes(window.to) ?? 1440
        let daySet = Set(window.days)
        var insideSpans: [(Date, Date)] = []

        if toMinute > fromMinute && !daySet.isEmpty {
            var cursor = calendar.startOfDay(for: start)
            while cursor < end {
                let next = calendar.date(byAdding: .day, value: 1, to: cursor)
                    ?? cursor.addingTimeInterval(86400)
                if next <= cursor { break }
                if daySet.contains(weekday(from: cursor)) {
                    let comps = calendar.dateComponents([.year, .month, .day], from: cursor)
                    func localTime(_ minutes: Int) -> Date? {
                        if minutes >= 1440 { return next }
                        var c = DateComponents()
                        c.year = comps.year
                        c.month = comps.month
                        c.day = comps.day
                        c.hour = minutes / 60
                        c.minute = minutes % 60
                        c.second = 0
                        return calendar.date(from: c)
                    }
                    if let windowStart = localTime(fromMinute), let windowEnd = localTime(toMinute) {
                        let a = max(max(windowStart, cursor), start)
                        let b = min(min(windowEnd, next), end)
                        if a < b { insideSpans.append((a, b)) }
                    }
                }
                cursor = next
            }
        }

        var pieces: [(Date, Date, Bool)] = []
        var current = start
        for inside in insideSpans {
            if current < inside.0 {
                let b = min(inside.0, end)
                if current < b { pieces.append((current, b, false)) }
            }
            let a = max(current, inside.0)
            let b = min(end, inside.1)
            if a < b { pieces.append((a, b, true)) }
            if inside.1 > current { current = inside.1 }
            if current >= end { break }
        }
        if current < end { pieces.append((current, end, false)) }
        return pieces
    }

    private func weekday(from date: Date) -> Weekday {
        switch calendar.component(.weekday, from: date) {
        case 1: return .sun
        case 2: return .mon
        case 3: return .tue
        case 4: return .wed
        case 5: return .thu
        case 6: return .fri
        default: return .sat
        }
    }
}

/// Parses strict 24-hour "HH:MM" text.
enum TimeText {
    static func minutes(_ text: String?) -> Int? {
        guard let text else { return nil }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 2, parts[1].count == 2,
              parts[0].allSatisfy({ $0.isASCII && $0.isNumber }),
              parts[1].allSatisfy({ $0.isASCII && $0.isNumber }),
              let hour = Int(parts[0]), let minute = Int(parts[1]),
              0...23 ~= hour, 0...59 ~= minute else { return nil }
        return hour * 60 + minute
    }
}
