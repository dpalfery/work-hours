import Foundation
import HoursCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Drafts rules with Apple's on-device model.
public struct AppleRuleModel: RuleModel {
    public init() {}

    public static var isAvailable: Bool {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            return SystemLanguageModel.default.isAvailable
        }
        #endif
        return false
    }

    public func draft(_ sentence: String, vocabulary: RuleVocabulary) async throws -> DraftFields {
        #if canImport(FoundationModels)
        if #available(macOS 26, *) {
            return try await AppleRuleSchema.draft(sentence, vocabulary: vocabulary)
        }
        #endif
        throw RuleDraftingError.modelUnavailable
    }
}

#if canImport(FoundationModels)
@available(macOS 26, *)
enum AppleRuleSchema {
    static func schema(for vocabulary: RuleVocabulary) throws -> GenerationSchema {
        let projectChoices = vocabulary.projects.filter { !$0.isEmpty }
        let projectSchema = DynamicGenerationSchema(
            name: "Project",
            description: "A project the rule applies to.",
            anyOf: projectChoices.isEmpty ? ["none"] : projectChoices
        )
        let projectsSchema = DynamicGenerationSchema(
            arrayOf: projectSchema,
            minimumElements: 0,
            maximumElements: max(1, projectChoices.count)
        )

        let codeChoices = vocabulary.codes.map(\.code).filter { !$0.isEmpty }
        let codeSchema = DynamicGenerationSchema(
            name: "Code",
            description: "A time code from the vocabulary.",
            anyOf: codeChoices.isEmpty ? ["none"] : codeChoices
        )
        let capSchema = DynamicGenerationSchema(
            name: "Cap",
            description: "A maximum number of hours, or not stated when there is no cap.",
            anyOf: [
                DynamicGenerationSchema(type: String.self, guides: [.constant("not stated")]),
                DynamicGenerationSchema(type: Double.self, guides: [.minimum(0), .maximum(24)]),
            ]
        )
        let stepSchema = DynamicGenerationSchema(name: "Step", properties: [
            .init(name: "code", description: "The time code to book to.", schema: codeSchema),
            .init(name: "maxHoursPerDay",
                  description: "Maximum hours per day for this step, or \"not stated\" when there is no cap.",
                  schema: capSchema),
        ])
        let stepsSchema = DynamicGenerationSchema(
            arrayOf: DynamicGenerationSchema(referenceTo: "Step"),
            minimumElements: 0,
            maximumElements: 8
        )

        let daySchema = DynamicGenerationSchema(
            name: "Day",
            description: "A day of the week, a group, or not stated.",
            anyOf: ["not stated", "every day", "weekdays", "weekends"] + Weekday.allCases.map(\.rawValue)
        )
        let daysSchema = DynamicGenerationSchema(arrayOf: daySchema, minimumElements: 1, maximumElements: 8)

        // A pattern guide is rejected by the on-device model (UnsupportedGuide), so times are
        // a "not stated" choice beside a plain string; plain-code checks reject bad times.
        let notStatedTime = DynamicGenerationSchema(
            type: String.self,
            guides: [.constant("not stated")]
        )
        let clockTime = DynamicGenerationSchema(type: String.self)
        let timeSchema = DynamicGenerationSchema(
            name: "Time",
            description: "24-hour HH:MM, or not stated.",
            anyOf: [notStatedTime, clockTime]
        )

        let actionSchema = DynamicGenerationSchema(
            name: "Action",
            description: "assign books time to codes; exclude ignores it.",
            anyOf: ["assign", "exclude"]
        )
        let leftoverSchema = DynamicGenerationSchema(
            name: "Leftover",
            description: "What happens after every step is full, or not stated.",
            anyOf: ["not stated", "review", "ignore", "nextRule"]
        )
        let outsideSchema = DynamicGenerationSchema(
            name: "OutsideWindow",
            description: "What happens outside the days and times, or not stated.",
            anyOf: ["not stated", "review", "ignore", "nextRule"]
        )

        let root = DynamicGenerationSchema(name: "RuleDraft", properties: [
            .init(name: "projects", description: "Projects the rule applies to.", schema: projectsSchema),
            .init(name: "action", description: "Assign or exclude.", schema: actionSchema),
            .init(name: "days", description: "Days the rule covers. Choose \"not stated\" when no days are given.",
                  schema: daysSchema),
            .init(name: "fromTime", description: "Window start as 24-hour HH:MM, or not stated.", schema: timeSchema),
            .init(name: "toTime", description: "Window end as 24-hour HH:MM, or not stated.", schema: timeSchema),
            .init(name: "steps", description: "Steps in order, earliest first. Each code comes from the vocabulary.",
                  schema: stepsSchema),
            .init(name: "leftover", description: "What happens after the steps are full, or not stated.",
                  schema: leftoverSchema),
            .init(name: "outsideWindow", description: "What happens outside the window, or not stated.",
                  schema: outsideSchema),
        ])
        return try GenerationSchema(root: root, dependencies: [stepSchema])
    }

    static func instructions(for vocabulary: RuleVocabulary) -> String {
        let projects = vocabulary.projects.joined(separator: ", ")
        let codes = vocabulary.codes.map { "\($0.code) (\($0.name))" }.joined(separator: ", ")
        return """
        Turn one sentence about work hours into one rule. Use only values from the schema.
        Use "not stated" whenever the sentence does not clearly state days, times, leftover or outside-window behaviour. Never guess.
        projects: projects named in the sentence. Known projects: \(projects).
        action: "exclude" only when the sentence says to ignore or not count something; otherwise "assign".
        days: days the rule covers. "weekdays" means Monday to Friday.
        fromTime and toTime: 24-hour HH:MM times. "8am" is 08:00, "6pm" is 18:00. Use "not stated" when no time is given.
        steps: in order. Each step has a code from the vocabulary and a maxHoursPerDay of a number or "not stated"; use "not stated" when the sentence gives no cap, never 0. "the rest", "anything over" and "then" introduce the next step or leftover.
        leftover: after every step is full: "review", "ignore" or "nextRule". Use "not stated" unless the sentence says.
        outsideWindow: outside the days and times: "review", "ignore" or "nextRule". Use "not stated" unless the sentence says.
        Codes: \(codes).

        Examples:
        "paper-boat on weekdays 8am to 6pm: first 2 hours ORCH, anything over that pre-sales"
        -> projects ["paper-boat"], action assign, days weekdays, fromTime 08:00, toTime 18:00, steps [ORCH maxHoursPerDay 2, PRESALES maxHoursPerDay not stated], leftover not stated, outsideWindow not stated.
        "ELM work between 9 and 5 goes to ELM up to 4 hours, then internal"
        -> projects ["ELM"], action assign, days not stated, fromTime 09:00, toTime 17:00, steps [ELM maxHoursPerDay 4, INTERNAL maxHoursPerDay not stated], leftover not stated, outsideWindow not stated.
        "ignore anything on LARK"
        -> projects ["LARK"], action exclude, days not stated, fromTime not stated, toTime not stated, steps [], leftover not stated, outsideWindow not stated.
        "ORCH goes to ORCH, 6 hours max, check with me after that"
        -> projects ["ORCH"], action assign, days not stated, fromTime not stated, toTime not stated, steps [ORCH maxHoursPerDay 6], leftover review, outsideWindow not stated.
        """
    }

    static func draft(_ sentence: String, vocabulary: RuleVocabulary) async throws -> DraftFields {
        let generationSchema = try schema(for: vocabulary)
        let session = LanguageModelSession(instructions: instructions(for: vocabulary))
        let response = try await session.respond(
            to: sentence,
            schema: generationSchema,
            options: GenerationOptions(sampling: .greedy)
        )
        return fields(from: response.content)
    }

    static func fields(from content: GeneratedContent) -> DraftFields {
        let rawProjects = (try? content.value([String].self, forProperty: "projects")) ?? []
        let projects = rawProjects.filter { $0 != "none" && $0 != "not stated" }

        let actionText = (try? content.value(String.self, forProperty: "action")) ?? "assign"
        let action: Rule.Action = actionText == "exclude" ? .exclude : .assign

        let rawDays = (try? content.value([String].self, forProperty: "days")) ?? []
        let days = normalizeSchemaDays(rawDays)

        let from = normalizeSchemaTime(try? content.value(String.self, forProperty: "fromTime"))
        let to = normalizeSchemaTime(try? content.value(String.self, forProperty: "toTime"))

        let rawSteps = (try? content.value([GeneratedContent].self, forProperty: "steps")) ?? []
        let steps: [DraftFields.Step] = rawSteps.compactMap { item in
            guard let code = try? item.value(String.self, forProperty: "code") else { return nil }
            let filtered = code == "none" ? "" : code
            let rawCap = try? item.value(Double.self, forProperty: "maxHoursPerDay")
            let cap: Double?
            if let rawCap, abs(rawCap) >= 0.0001 {
                cap = rawCap
            } else {
                cap = nil
            }
            return DraftFields.Step(code: filtered, maxHoursPerDay: cap)
        }

        let leftover = normalizeFallback(try? content.value(String.self, forProperty: "leftover"))
        let outside = normalizeFallback(try? content.value(String.self, forProperty: "outsideWindow"))

        return DraftFields(projects: projects, action: action, days: days, from: from, to: to,
                           steps: steps, leftover: leftover, outsideWindow: outside)
    }

    private static func normalizeSchemaDays(_ raw: [String]) -> [String]? {
        guard !raw.isEmpty else { return nil }
        var days: [Weekday] = []
        for value in raw {
            switch value.lowercased() {
            case "not stated":
                continue
            case "every day":
                for day in Weekday.allCases where !days.contains(day) { days.append(day) }
            case "weekdays", "workdays":
                for day in Weekday.workdays where !days.contains(day) { days.append(day) }
            case "weekends":
                for day in [Weekday.sat, .sun] where !days.contains(day) { days.append(day) }
            default:
                if let day = Weekday(rawValue: value.lowercased()), !days.contains(day) {
                    days.append(day)
                }
            }
        }
        guard !days.isEmpty else { return nil }
        let ordered = Weekday.allCases.filter { days.contains($0) }.map(\.rawValue)
        return ordered
    }

    private static func normalizeSchemaTime(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased() == "not stated" { return nil }
        return trimmed
    }

    private static func normalizeFallback(_ raw: String?) -> Rule.Fallback? {
        guard let raw else { return nil }
        switch raw.lowercased() {
        case "review": return .review
        case "ignore": return .ignore
        case "nextrule", "next rule": return .nextRule
        default: return nil
        }
    }
}
#endif
