---
id: tasks/6b-rule-drafting
title: "Task 6b: turn a sentence into a rule"
doc-type: plan
status: superseded
component: RuleDrafting
owner: 'dave'
last-reviewed: 2026-12-31
---

> **Deprecated.** Superseded by the archived plan [`1-initial-scaffold`](../archive/plans/1-initial-scaffold.md). Do not use as current guidance.

# Task 6b: turn a sentence into a rule

Folder: `Sources/RuleDrafting`, `Tests/RuleDraftingTests`. You may add the `HoursEngine` dependency for this module in `Package.swift` (for `RuleValidator`); change nothing else there.

The user types "paper-boat on weekdays 8am to 6pm: first 2 hours ORCH, anything over that pre-sales" and gets a draft `Rule`. Apple's on-device model (`FoundationModels`, macOS 26+) writes the draft. It is often wrong, so plain code must catch mistakes. The model never decides anything alone.

```swift
public protocol RuleModel: Sendable { func draft(_ sentence: String, vocabulary: RuleVocabulary) async throws -> DraftFields }
public struct RuleVocabulary: Sendable { public init(projects: [String], codes: [TimeCode]) }
public struct RuleDraft: Sendable {
    public var rule: Rule
    public var assumptions: [String]   // things the user did not say, such as "Every day, because no days were given"
    public var problems: [String]      // mismatches between the sentence and the rule; any problem blocks saving as is
}
public struct RuleDrafter: Sendable {
    public init(model: any RuleModel)
    public func draft(_ sentence: String, vocabulary: RuleVocabulary) async throws -> RuleDraft
}
public struct AppleRuleModel: RuleModel { public static var isAvailable: Bool { get } }
```

`DraftFields` is your own plain struct of what the model returned.

**What testing the real model showed**
- Free text for projects and codes made it invent names. Use `DynamicGenerationSchema(name:anyOf:)` built from the vocabulary, so it can only choose real ones.
- It needs "not stated" as a choice for days, times and leftover, or it invents them.
- Keep these examples in the instructions, with greedy sampling: "ELM work between 9 and 5 goes to ELM up to 4 hours, then internal"; "ignore anything on LARK"; "ORCH goes to ORCH, 6 hours max, check with me after that".
- With all that, 4 of 8 sentences were still wrong: it dropped a second code ("the rest to pre-sales"), dropped caps ("max 3 hours"), and turned "split 50/50" into caps of 25.

**Checks, in plain code, over the user's own sentence**
- Every number in the sentence is used as a time or cap, and every time and cap in the rule comes from the sentence ("two" counts as 2; 8-6 can mean 08:00 to 18:00).
- Every code and project mentioned (by code, name, or a word in its name, such as "pre-sales" or "business development") is in the rule, and the rule has none that were not mentioned. One word can be both a project and a code, such as ORCH.
- "Never", "ignore" and "don't count" match `exclude`, or an ignored fallback.
- "The rest", "anything over" and "then" need a further step or a leftover.
- Percentages, "split", "half", weekly or monthly limits and "every other" are not supported: say so.
- Add the messages from `RuleValidator`.

Defaults when not stated: every day, all day, `leftover` review, `outsideWindow` nextRule. Record each default used as an assumption. "During the day" with times is not a statement about weekdays.

`import FoundationModels` behind `#if canImport` and `@available(macOS 26, *)`. The app must work without it.

**Tests** use a fake model that returns right and wrong fields. Cover about 40 sentences, including every failure above; each wrong draft must produce a problem and each right one none. Add one test that calls the real model only when `HOURS_TEST_APPLE_MODEL=1`, prints how many of the 40 were right, wrong and flagged, and wrong but not flagged, and fails if that last number is not 0. Run it once and report the numbers.
