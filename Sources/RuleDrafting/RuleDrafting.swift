import Foundation
import HoursCore

/// What the model returns for one sentence, before plain-code checks and defaults.
public struct DraftFields: Sendable, Equatable {
    public struct Step: Sendable, Equatable {
        public var code: String
        public var maxHoursPerDay: Double?

        public init(code: String, maxHoursPerDay: Double? = nil) {
            self.code = code
            self.maxHoursPerDay = maxHoursPerDay
        }
    }

    public var projects: [String]
    public var action: Rule.Action
    /// Nil means the model chose "not stated".
    public var days: [String]?
    /// Strict 24-hour "HH:MM", or nil when not stated.
    public var from: String?
    public var to: String?
    public var steps: [Step]
    public var leftover: Rule.Fallback?
    public var outsideWindow: Rule.Fallback?

    public init(projects: [String] = [], action: Rule.Action = .assign, days: [String]? = nil,
                from: String? = nil, to: String? = nil, steps: [Step] = [],
                leftover: Rule.Fallback? = nil, outsideWindow: Rule.Fallback? = nil) {
        self.projects = projects
        self.action = action
        self.days = days
        self.from = from
        self.to = to
        self.steps = steps
        self.leftover = leftover
        self.outsideWindow = outsideWindow
    }
}

/// The projects and codes a rule may use.
public struct RuleVocabulary: Sendable {
    public var projects: [String]
    public var codes: [TimeCode]

    public init(projects: [String], codes: [TimeCode]) {
        self.projects = projects
        self.codes = codes
    }
}

/// A drafted rule with the assumptions made and any mismatches with the sentence.
public struct RuleDraft: Sendable {
    public var rule: Rule
    /// Things the user did not say, such as "Every day, because no days were given."
    public var assumptions: [String]
    /// Mismatches between the sentence and the rule; any problem blocks saving as is.
    public var problems: [String]

    public init(rule: Rule, assumptions: [String] = [], problems: [String] = []) {
        self.rule = rule
        self.assumptions = assumptions
        self.problems = problems
    }
}

/// A model that turns a sentence into draft fields.
public protocol RuleModel: Sendable {
    func draft(_ sentence: String, vocabulary: RuleVocabulary) async throws -> DraftFields
}

public enum RuleDraftingError: Error, LocalizedError, Sendable {
    case modelUnavailable

    public var errorDescription: String? {
        switch self {
        case .modelUnavailable:
            return "On-device rule drafting is not available on this Mac."
        }
    }
}

/// Drafts a rule with the model, then checks it against the sentence in plain code.
public struct RuleDrafter: Sendable {
    private let model: any RuleModel

    public init(model: any RuleModel) {
        self.model = model
    }

    public func draft(_ sentence: String, vocabulary: RuleVocabulary) async throws -> RuleDraft {
        let fields = try await model.draft(sentence, vocabulary: vocabulary)
        return RuleChecker.draft(sentence: sentence, fields: fields, vocabulary: vocabulary)
    }
}
