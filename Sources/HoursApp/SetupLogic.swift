import Foundation
import HoursCore
import HoursEngine

public struct SetupImportError: Error, LocalizedError, Sendable, Equatable {
    public let problems: [String]

    public init(problems: [String]) {
        self.problems = problems
    }

    public var errorDescription: String? {
        problems.isEmpty ? "The setup file has problems." : problems.joined(separator: "\n")
    }
}

public enum SetupValidation {
    /// Lists every problem in a setup file in plain English. Empty means valid.
    public static func problems(in setup: SetupFile,
                                existingProjects: [ProjectDefinition] = [],
                                existingCodes: [TimeCode] = [],
                                existingSources: SourcesConfig = SourcesConfig()) -> [String] {
        var problems: [String] = []
        if setup.version < 1 || setup.version > SetupFile.currentVersion {
            problems.append("Unknown setup file version: \(setup.version)")
        }

        if let projects = setup.projects {
            var seen = Set<String>()
            for project in projects {
                if project.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    problems.append("A project name cannot be blank.")
                } else if !seen.insert(project.name).inserted {
                    problems.append("Duplicate project name: \(project.name)")
                }
                for pattern in project.patterns {
                    if pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        problems.append("A pattern for project \(project.name) cannot be empty.")
                        continue
                    }
                    do {
                        _ = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
                    } catch {
                        problems.append("Pattern \"\(pattern)\" for project \(project.name) is not valid.")
                    }
                }
            }
        }

        if let codes = setup.codes {
            var seen = Set<String>()
            for code in codes {
                let label = code.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "(blank)" : code.code
                if code.code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    problems.append("A code cannot be blank.")
                } else if !seen.insert(code.code).inserted {
                    problems.append("Duplicate code: \(code.code)")
                }
                if code.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    problems.append("The name for code \(label) cannot be blank.")
                }
            }
        }

        let effectiveProjects = SetupImportLogic.mergedProjects(
            current: existingProjects, incoming: setup.projects ?? []
        ).map(\.name)
        let effectiveCodes = SetupImportLogic.mergedCodes(
            current: existingCodes, incoming: setup.codes ?? []
        )

        if let rules = setup.rules {
            var seenIDs = Set<UUID>()
            for rule in rules {
                if rule.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    problems.append("A rule name cannot be blank.")
                }
                if !seenIDs.insert(rule.id).inserted {
                    problems.append("Duplicate rule ID: \(rule.id.uuidString)")
                }
                problems.append(contentsOf: RuleValidator.problems(
                    in: rule, codes: effectiveCodes, projects: effectiveProjects
                ))
            }
        }
        if let sources = setup.sources {
            let merged = existingSources.perMac.merging(sources)
            problems.append(contentsOf: SourcesValidation.problems(in: merged))
        }
        return problems
    }

    /// Warnings for a setup file that do not stop it from being imported, such as a missing folder.
    public static func warnings(in setup: SetupFile, home: URL) -> [String] {
        guard let sources = setup.sources else { return [] }
        return SourcesValidation.warnings(in: sources, home: home)
    }
}

public struct SetupImportCounts: Equatable, Sendable {
    public var projectsAdded = 0
    public var projectsChanged = 0
    public var codesAdded = 0
    public var codesChanged = 0
    public var rulesAdded = 0
    public var rulesChanged = 0

    public var totalAdded: Int { projectsAdded + codesAdded + rulesAdded }
    public var totalChanged: Int { projectsChanged + codesChanged + rulesChanged }

    public init(projectsAdded: Int = 0, projectsChanged: Int = 0,
                codesAdded: Int = 0, codesChanged: Int = 0,
                rulesAdded: Int = 0, rulesChanged: Int = 0) {
        self.projectsAdded = projectsAdded
        self.projectsChanged = projectsChanged
        self.codesAdded = codesAdded
        self.codesChanged = codesChanged
        self.rulesAdded = rulesAdded
        self.rulesChanged = rulesChanged
    }

    public var summary: String {
        "\(projectsAdded) projects added, \(projectsChanged) changed; "
            + "\(codesAdded) codes added, \(codesChanged) changed; "
            + "\(rulesAdded) rules added, \(rulesChanged) changed."
    }
}

public enum SetupImportLogic {
    public static func counts(for setup: SetupFile,
                              projects: [ProjectDefinition],
                              codes: [TimeCode],
                              rules: [Rule]) -> SetupImportCounts {
        var counts = SetupImportCounts()
        if let incoming = setup.projects {
            let current = Dictionary(projects.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
            for item in unique(incoming, id: \.name) {
                if let old = current[item.name] {
                    if old != item { counts.projectsChanged += 1 }
                } else {
                    counts.projectsAdded += 1
                }
            }
        }
        if let incoming = setup.codes {
            let current = Dictionary(codes.map { ($0.code, $0) }, uniquingKeysWith: { first, _ in first })
            for item in unique(incoming, id: \.code) {
                if let old = current[item.code] {
                    if old != item { counts.codesChanged += 1 }
                } else {
                    counts.codesAdded += 1
                }
            }
        }
        if let incoming = setup.rules {
            let current = Dictionary(rules.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for item in unique(incoming, id: \.id) {
                if let old = current[item.id] {
                    if old != item { counts.rulesChanged += 1 }
                } else {
                    counts.rulesAdded += 1
                }
            }
        }
        return counts
    }

    public static func mergedProjects(current: [ProjectDefinition],
                                      incoming: [ProjectDefinition]) -> [ProjectDefinition] {
        merged(current: current, incoming: incoming, id: \.name)
    }

    public static func mergedCodes(current: [TimeCode], incoming: [TimeCode]) -> [TimeCode] {
        merged(current: current, incoming: incoming, id: \.code)
    }

    /// New rules keep their order from the file and go before existing ones.
    public static func mergedRules(current: [Rule], incoming: [Rule]) -> [Rule] {
        var incomingByID: [UUID: Rule] = [:]
        for rule in incoming where incomingByID[rule.id] == nil { incomingByID[rule.id] = rule }
        let existing = Set(current.map(\.id))
        var added: [Rule] = []
        var seen = Set<UUID>()
        for rule in incoming where !existing.contains(rule.id) {
            guard seen.insert(rule.id).inserted else { continue }
            added.append(rule)
        }
        return added + current.map { incomingByID[$0.id] ?? $0 }
    }

    private static func merged<T>(current: [T], incoming: [T], id: (T) -> String) -> [T] {
        var incomingByID: [String: T] = [:]
        for item in incoming where incomingByID[id(item)] == nil { incomingByID[id(item)] = item }
        var seen = Set<String>()
        var result: [T] = []
        for item in current {
            let key = id(item)
            seen.insert(key)
            result.append(incomingByID[key] ?? item)
        }
        for item in incoming {
            let key = id(item)
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(item)
        }
        return result
    }

    private static func unique<T, ID: Hashable>(_ items: [T], id: (T) -> ID) -> [T] {
        var seen = Set<ID>()
        return items.filter { seen.insert(id($0)).inserted }
    }
}

/// Pure logic for the "Your projects and codes" step in the setup window.
public struct SetupStepState: Equatable, Sendable {
    public var hasCodes: Bool
    public var startedEmpty: Bool
    public var meConfirmed: Bool

    public var projectsAndCodesDone: Bool { hasCodes || startedEmpty }
    public var isDone: Bool { projectsAndCodesDone && meConfirmed }

    public init(hasCodes: Bool, startedEmpty: Bool, meConfirmed: Bool) {
        self.hasCodes = hasCodes
        self.startedEmpty = startedEmpty
        self.meConfirmed = meConfirmed
    }
}

public enum SetupStepLogic {
    public static func state(hasCodes: Bool, startedEmpty: Bool, meConfirmed: Bool) -> SetupStepState {
        SetupStepState(hasCodes: hasCodes, startedEmpty: startedEmpty, meConfirmed: meConfirmed)
    }

    public static func isDone(hasCodes: Bool, startedEmpty: Bool, meConfirmed: Bool) -> Bool {
        state(hasCodes: hasCodes, startedEmpty: startedEmpty, meConfirmed: meConfirmed).isDone
    }

    /// The window closes by itself only when Full Disk Access is on and this step is done.
    public static func shouldCloseByItself(fullDiskAccessGranted: Bool, state: SetupStepState) -> Bool {
        fullDiskAccessGranted && state.isDone
    }
}
