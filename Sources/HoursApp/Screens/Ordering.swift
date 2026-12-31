import Foundation
import HoursCore

public enum Ordering {
    /// Moves items with SwiftUI `onMove` semantics: `destination` is an offset in the list
    /// before the moved items are removed.
    public static func move<T>(_ items: [T], from offsets: IndexSet, to destination: Int) -> [T] {
        let valid = offsets.filter { $0 >= 0 && $0 < items.count }.sorted()
        guard !valid.isEmpty else { return items }
        let moving = valid.map { items[$0] }
        let destination = max(0, min(destination, items.count))
        let removedBefore = valid.filter { $0 < destination }.count
        var result = items
        for index in valid.reversed() {
            result.remove(at: index)
        }
        let insertAt = max(0, min(result.count, destination - removedBefore))
        result.insert(contentsOf: moving, at: insertAt)
        return result
    }

    public static func move<T>(_ items: [T], from index: Int, to finalIndex: Int) -> [T] {
        guard items.indices.contains(index) else { return items }
        let destination = max(0, min(items.count - 1, finalIndex))
        var result = items
        let item = result.remove(at: index)
        result.insert(item, at: destination)
        return result
    }
}

public enum RuleOrdering {
    public static func move(_ rules: [Rule], from offsets: IndexSet, to destination: Int) -> [Rule] {
        Ordering.move(rules, from: offsets, to: destination)
    }

    public static func move(_ rules: [Rule], from index: Int, to finalIndex: Int) -> [Rule] {
        Ordering.move(rules, from: index, to: finalIndex)
    }

    /// Replaces a rule with the same id, or inserts a new rule at the top so it is tried first.
    public static func upsert(_ rule: Rule, in rules: [Rule], insertingAtTop: Bool = true) -> [Rule] {
        if let index = rules.firstIndex(where: { $0.id == rule.id }) {
            var result = rules
            result[index] = rule
            return result
        }
        return insertingAtTop ? [rule] + rules : rules + [rule]
    }
}

public enum CodeSettings {
    public static func rules(using code: String, in rules: [Rule]) -> [Rule] {
        rules.filter { rule in rule.assign.contains { $0.code == code } }
    }

    public static func ruleNames(using code: String, in rules: [Rule]) -> [String] {
        CodeSettings.rules(using: code, in: rules).map(\.name)
    }

    public static func removalOutcome(code: String, rules: [Rule]) -> CodeRemovalOutcome {
        let names = ruleNames(using: code, in: rules)
        return names.isEmpty ? .remove : .ask(rules: names)
    }

    public static func removalMessage(code: String, rules: [Rule]) -> String {
        let names = ruleNames(using: code, in: rules)
        guard !names.isEmpty else { return "Remove \(code)?" }
        return "\(names.joined(separator: ", ")) \(names.count == 1 ? "uses" : "use") \(code). Turn it inactive instead?"
    }

    public static func removing(code: String, from codes: [TimeCode]) -> [TimeCode] {
        codes.filter { $0.code != code }
    }

    public static func settingActive(code: String, active: Bool, in codes: [TimeCode]) -> [TimeCode] {
        codes.map { item in
            guard item.code == code else { return item }
            var copy = item
            copy.active = active
            return copy
        }
    }

    public static func validationProblem(for code: TimeCode, existing: [TimeCode], originalCode: String? = nil) -> String? {
        let trimmed = code.code.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return "Enter a code" }
        if code.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Enter a name" }
        let duplicate = existing.contains { item in
            item.code == trimmed && item.code != originalCode
        }
        return duplicate ? "A code with that name already exists" : nil
    }

    public static func upserting(_ code: TimeCode, in codes: [TimeCode], originalCode: String? = nil) -> [TimeCode] {
        if let original = originalCode, let index = codes.firstIndex(where: { $0.code == original }) {
            var result = codes
            result[index] = code
            return result
        }
        if let index = codes.firstIndex(where: { $0.code == code.code }) {
            var result = codes
            result[index] = code
            return result
        }
        return codes + [code]
    }
}

public enum CodeRemovalOutcome: Sendable, Equatable {
    case remove
    case ask(rules: [String])

    public var rulesToWarn: [String] {
        if case .ask(let rules) = self { return rules }
        return []
    }
}
