---
id: tasks/6-engine
title: "Task 6: hours engine and rules"
doc-type: plan
status: superseded
component: HoursEngine
owner: 'dave'
last-reviewed: 2026-12-31
---

> **Deprecated.** Superseded by the archived plan [`1-initial-scaffold`](../archive/plans/1-initial-scaffold.md). Do not use as current guidance.

# Task 6: hours engine and rules

Folder: `Sources/HoursEngine`, `Tests/HoursEngineTests`.

Pure functions: no files, no clock, no randomness. The same input in any order gives the same output, because both Macs calculate separately and must agree.

```swift
public struct Engine: Sendable {
    public init(calendar: Calendar)
    public func blocks(for day: DayKey, evidence: [Evidence]) -> [WorkBlock]
    public func allocate(_ blocks: [WorkBlock], day: DayKey, rules: [Rule], codes: [TimeCode], corrections: [Correction]) -> DayResult
    public func result(for day: DayKey, evidence: [Evidence], rules: [Rule], codes: [TimeCode], corrections: [Correction]) -> DayResult
}
public enum RuleValidator { public static func problems(in rule: Rule, codes: [TimeCode], projects: [String]) -> [String] }
public enum RuleDescriber { public static func sentence(for rule: Rule, codes: [TimeCode]) -> String }
```

**Blocks.** Work in 5-minute slots. Each slot gets at most one project, chosen in this order:
1. `.call`: high. If two calls overlap, the one with more time in that hour wins; break ties by name.
2. `.journalMeeting`: medium.
3. Activity, from commits, git actions, prompts, file edits, shared files and visits. Join signs of one project no more than 30 minutes apart into a run, and start it 15 minutes before its first sign. High with two or more kinds of evidence, else medium. A run made only of visits and shared files needs at least 3 of them, and is low. When runs compete for a slot, prefer stronger kinds (commit and prompt, then file edit, git action, then the rest), then the nearest sign, then name.
4. `.callTail`: low, and only if the user was present.
5. `.plannedMeeting`: low, and only if present.
6. Present with nothing else: a block with no project, low.

**Presence.** `.appFocus` shows someone at that Mac, stretched by 10 minutes each way. Activity from a Mac that reported any app use that day counts only near its own presence: agents commit overnight. If a Mac reported no app use that day, accept its activity, but at most medium. File evidence can come from either Mac, so it needs presence on any Mac, and is accepted if none reported. `.agentActivity` never makes a block; it may only add to a reason. `.journalNote` can raise an overlapping block of the same project by one level, no more.

**Allocation.** Go through blocks in time order. A correction beats everything. Then the first enabled rule that matches the project: split blocks exactly at window edges and caps. A rule cap is per rule and code per day. Steps, `leftover` and `outsideWindow` work as documented in `Rule.swift`; `exclude` gives `.ignored`. With no deciding rule, use the first active code whose `projects` has the project. With none, or no project, the status is `.review`; a `repo:` project or `Private` with no rule or code is `.ignored`. A step naming a missing or inactive code gives `.review`, never a silent booking.

Allocations never overlap, and their total equals the blocks' total. Test that with a few hundred seeded random days. Also test: the default paper-boat rule (3.5 h on a weekday gives 2 h ORCH and 1.5 h PRESALES; the same on a Saturday is ignored), rule order, every fallback, clock-change days, evidence crossing midnight, overlapping activity on two Macs, and shuffled input.

`RuleValidator` reports unknown codes and projects, bad times, `from` not before `to`, no days, caps not above 0 or over 24, steps after an uncapped step, and an assign rule with no steps. `RuleDescriber` writes plain English, such as "Paper-boat on weekdays, 8:00 AM–6:00 PM: first 2 h to Orchard Health, then the rest to Business development / pre-sales. Other times aren't counted."
