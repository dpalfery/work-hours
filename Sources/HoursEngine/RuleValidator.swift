import Foundation
import HoursCore

public enum RuleValidator {
    /// Lists what is wrong with a rule, in plain English. Empty means valid.
    public static func problems(in rule: Rule, codes: [TimeCode], projects: [String]) -> [String] {
        var problems: [String] = []

        let knownCodes = Set(codes.map(\.code))
        var seenCodes = Set<String>()
        for step in rule.assign where !knownCodes.contains(step.code) && seenCodes.insert(step.code).inserted {
            problems.append("Unknown code: \(step.code)")
        }

        if rule.match.projects.isEmpty {
            problems.append("No projects selected")
        }
        let knownProjects = Set(projects)
        var seenProjects = Set<String>()
        for project in rule.match.projects where !knownProjects.contains(project)
            && seenProjects.insert(project).inserted {
            problems.append("Unknown project: \(project)")
        }

        let from = TimeText.minutes(rule.when.from)
        let to = TimeText.minutes(rule.when.to)
        if let rawFrom = rule.when.from, TimeText.minutes(rawFrom) == nil {
            problems.append("Bad from time: \(rawFrom)")
        }
        if let rawTo = rule.when.to, TimeText.minutes(rawTo) == nil {
            problems.append("Bad to time: \(rawTo)")
        }
        if let from, let to, from >= to {
            problems.append("From time must be before to time")
        }

        if rule.when.days.isEmpty {
            problems.append("No days selected")
        }

        for step in rule.assign {
            if let cap = step.maxHoursPerDay {
                if !cap.isFinite || cap <= 0 || cap > 24 {
                    problems.append("Invalid cap for \(step.code): must be above 0 and at most 24")
                }
            }
        }

        if let firstUncapped = rule.assign.firstIndex(where: { $0.maxHoursPerDay == nil }),
           firstUncapped < rule.assign.count - 1 {
            problems.append("Steps after an uncapped step are never reached")
        }

        if rule.action == .assign && rule.assign.isEmpty {
            problems.append("Assign rule has no steps")
        }

        return problems
    }
}
