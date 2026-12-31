import Foundation
import HoursCore
import HoursEngine
import RuleDrafting

public enum RuleVocabularyBuilder {
    /// Active codes, saved projects, plus every project seen lately that is not a `repo:` folder.
    public static func vocabulary(codes: [TimeCode], projects: [ProjectDefinition],
                                  results: [DayResult]) -> RuleVocabulary {
        let activeCodes = codes.filter(\.active)
        let names = projects.map(\.name).filter { !$0.isEmpty }
        var seen = Set(names)
        var extra = Set<String>()
        for result in results {
            for allocation in result.allocations {
                guard let project = allocation.project, !project.isEmpty, !project.hasPrefix("repo:") else { continue }
                if seen.insert(project).inserted {
                    extra.insert(project)
                }
            }
        }
        return RuleVocabulary(projects: names + extra.sorted(), codes: activeCodes)
    }
}

public struct RuleForm: Sendable, Equatable {
    public struct Step: Sendable, Equatable, Identifiable {
        public var id: UUID
        public var code: String
        public var maxHoursPerDay: Double?

        public init(id: UUID = UUID(), code: String, maxHoursPerDay: Double? = nil) {
            self.id = id
            self.code = code
            self.maxHoursPerDay = maxHoursPerDay
        }
    }

    public var id: UUID
    public var name: String
    public var enabled: Bool
    public var action: Rule.Action
    public var projects: [String]
    public var days: Set<Weekday>
    public var from: String
    public var to: String
    public var steps: [Step]
    public var leftover: Rule.Fallback
    public var outsideWindow: Rule.Fallback
    public var sourceText: String?

    public init(id: UUID = UUID(), name: String = "", enabled: Bool = true,
                action: Rule.Action = .assign, projects: [String] = [],
                days: Set<Weekday> = Set(Weekday.allCases), from: String = "", to: String = "",
                steps: [Step] = [], leftover: Rule.Fallback = .review,
                outsideWindow: Rule.Fallback = .nextRule, sourceText: String? = nil) {
        self.id = id
        self.name = name
        self.enabled = enabled
        self.action = action
        self.projects = projects
        self.days = days
        self.from = from
        self.to = to
        self.steps = steps
        self.leftover = leftover
        self.outsideWindow = outsideWindow
        self.sourceText = sourceText
    }

    public init(rule: Rule) {
        self.init(id: rule.id, name: rule.name, enabled: rule.enabled, action: rule.action,
                  projects: rule.match.projects, days: Set(rule.when.days),
                  from: rule.when.from ?? "", to: rule.when.to ?? "",
                  steps: rule.assign.map { Step(code: $0.code, maxHoursPerDay: $0.maxHoursPerDay) },
                  leftover: rule.leftover, outsideWindow: rule.outsideWindow,
                  sourceText: rule.sourceText)
    }

    public var rule: Rule {
        Rule(id: id, name: name, enabled: enabled, action: action,
             match: .init(projects: projects),
             when: .init(days: Weekday.allCases.filter { days.contains($0) },
                         from: trimmed(from), to: trimmed(to)),
             assign: steps.map { Rule.Step(code: $0.code, maxHoursPerDay: $0.maxHoursPerDay) },
             leftover: leftover, outsideWindow: outsideWindow, sourceText: sourceText)
    }

    /// A new rule for "Always do this for <project>".
    public static func alwaysRule(project: String, code: String?) -> RuleForm {
        let trimmedCode = code?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasCode = !trimmedCode.isEmpty
        return RuleForm(
            name: "\(project) rule",
            enabled: true,
            action: hasCode ? .assign : .exclude,
            projects: [project],
            days: Set(Weekday.allCases),
            from: "",
            to: "",
            steps: hasCode ? [Step(code: trimmedCode, maxHoursPerDay: nil)] : [],
            leftover: .review,
            outsideWindow: .nextRule,
            sourceText: nil
        )
    }

    private func trimmed(_ text: String) -> String? {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

public struct RuleEditingState: Sendable {
    public var form: RuleForm
    public let vocabulary: RuleVocabulary
    public var assumptions: [String]
    public var draftProblems: [String]
    public var editedSinceDraft: Bool

    public init(form: RuleForm, vocabulary: RuleVocabulary, assumptions: [String] = [],
                draftProblems: [String] = [], editedSinceDraft: Bool = true) {
        self.form = form
        self.vocabulary = vocabulary
        self.assumptions = assumptions
        self.draftProblems = draftProblems
        self.editedSinceDraft = editedSinceDraft
    }

    public init(draft: RuleDraft, vocabulary: RuleVocabulary) {
        self.init(form: RuleForm(rule: draft.rule), vocabulary: vocabulary,
                  assumptions: draft.assumptions, draftProblems: draft.problems,
                  editedSinceDraft: false)
    }

    public var validatorProblems: [String] {
        RuleValidator.problems(in: form.rule, codes: vocabulary.codes, projects: vocabulary.projects)
    }

    /// Problems that stop saving. Draft problems block until the form is edited; validator
    /// problems always block.
    public var blockingProblems: [String] {
        let validator = validatorProblems
        if editedSinceDraft { return validator }
        var combined = draftProblems
        for problem in validator where !combined.contains(problem) {
            combined.append(problem)
        }
        return combined
    }

    public var canSave: Bool {
        blockingProblems.isEmpty
    }

    public mutating func update(form newForm: RuleForm) {
        guard newForm != form else { return }
        // A new name does not fix what the draft got wrong.
        var renamed = form
        renamed.name = newForm.name
        renamed.enabled = newForm.enabled
        renamed.sourceText = newForm.sourceText
        let changesRule = newForm != renamed
        form = newForm
        guard changesRule else { return }
        editedSinceDraft = true
        draftProblems = []
    }
}

public enum RulePreviewDays {
    /// The last `count` unconfirmed days in the model window, newest first.
    public static func lastUnconfirmed(from results: [DayResult], count: Int = 14) -> [DayKey] {
        guard count > 0 else { return [] }
        return results
            .filter { $0.confirmedAt == nil }
            .map(\.day)
            .sorted(by: >)
            .prefix(count)
            .map { $0 }
    }
}

public struct RulePreviewRow: Sendable, Equatable, Identifiable {
    public let code: String
    public let before: TimeInterval
    public let after: TimeInterval

    public var delta: TimeInterval { after - before }
    public var changed: Bool { abs(delta) > 0.0001 }
    public var id: String { code }

    public init(code: String, before: TimeInterval, after: TimeInterval) {
        self.code = code
        self.before = before
        self.after = after
    }
}

public enum RulePreviewDisplay {
    public static func rows(_ preview: RulePreview, codeOrder: [String] = []) -> [RulePreviewRow] {
        let order = codeOrder.enumerated().reduce(into: [String: Int]()) { map, item in
            if map[item.element] == nil { map[item.element] = item.offset }
        }
        let codes = Set(preview.before.keys).union(preview.after.keys).sorted { a, b in
            let ia = order[a] ?? Int.max
            let ib = order[b] ?? Int.max
            if ia != ib { return ia < ib }
            return a < b
        }
        return codes.map { code in
            RulePreviewRow(code: code, before: preview.before[code] ?? 0, after: preview.after[code] ?? 0)
        }.filter { $0.before > 0 || $0.after > 0 }
    }
}

public enum RuleDraftingSupport {
    public static var isAvailable: Bool {
        AppleRuleModel.isAvailable
    }

    public static let unavailableMessage = "Describing a rule needs Apple's on-device model, which is not available on this Mac."
}
