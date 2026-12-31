import Foundation
import HoursCore

public struct RepoProjectSuggestion: Sendable, Equatable, Identifiable {
    public let project: String
    public let name: String
    public let lastSeen: DayKey
    public let total: TimeInterval

    public var id: String { project }

    public init(project: String, name: String, lastSeen: DayKey, total: TimeInterval) {
        self.project = project
        self.name = name
        self.lastSeen = lastSeen
        self.total = total
    }
}

public enum ProjectSettings {
    /// Warnings for patterns that do not compile as case-insensitive regular expressions.
    public static func patternWarnings(for patterns: [String]) -> [String] {
        patterns.compactMap { pattern in
            if pattern.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return "A pattern cannot be empty"
            }
            do {
                _ = try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
                return nil
            } catch {
                return "Pattern \"\(pattern)\" is not valid"
            }
        }
    }

    public static func warnings(for project: ProjectDefinition) -> [String] {
        patternWarnings(for: project.patterns)
    }

    /// The project a test path or title matches, or nil.
    public static func matchedProject(for text: String, definitions: [ProjectDefinition]) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let matcher = ProjectMatcher(definitions)
        let looksLikePath = trimmed.hasPrefix("/") || trimmed.hasPrefix("~") || trimmed.contains("/")
        return looksLikePath ? matcher.project(forFolder: trimmed) : matcher.project(in: trimmed)
    }

    private static let wordPrefix = "(?<![A-Za-z0-9])"
    private static let wordSuffix = "(?![A-Za-z0-9])"
    private static let wordSeparator = "[ _-]?"

    /// A plain word as an escaped pattern: ignores case, lets a space match `-`, `_` or nothing,
    /// and does not match inside a longer word.
    public static func plainPattern(for word: String) -> String? {
        let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let pieces = trimmed.split(whereSeparator: { $0.isWhitespace })
            .map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !pieces.isEmpty else { return nil }
        return wordPrefix + pieces.joined(separator: wordSeparator) + wordSuffix
    }

    /// The plain word for a pattern made by `plainPattern(for:)`, or nil for other patterns.
    public static func plainWord(from pattern: String) -> String? {
        guard pattern.hasPrefix(wordPrefix), pattern.hasSuffix(wordSuffix) else { return nil }
        let start = pattern.index(pattern.startIndex, offsetBy: wordPrefix.count)
        let end = pattern.index(pattern.endIndex, offsetBy: -wordSuffix.count)
        guard start < end else { return nil }
        let body = String(pattern[start..<end])
        let pieces = body.components(separatedBy: wordSeparator)
        let words = pieces.map { unescape($0) }
        guard words.allSatisfy({ !$0.isEmpty }) else { return nil }
        let word = words.joined(separator: " ")
        return word.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : word
    }

    private static func unescape(_ text: String) -> String {
        var result = ""
        var escaped = false
        for character in text {
            if escaped {
                result.append(character)
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else {
                result.append(character)
            }
        }
        if escaped { result.append("\\") }
        return result
    }

    /// Turns one plain word per line into patterns, skipping blank lines.
    public static func patterns(fromPlainText text: String) -> [String] {
        var result: [String] = []
        for line in text.split(whereSeparator: \.isNewline) {
            guard let pattern = plainPattern(for: String(line)), !result.contains(pattern) else { continue }
            result.append(pattern)
        }
        return result
    }

    /// Patterns made from plain words, shown as their words again.
    public static func plainWords(from patterns: [String]) -> [String] {
        patterns.compactMap { plainWord(from: $0) }
    }

    public static func isPlainPattern(_ pattern: String) -> Bool {
        plainWord(from: pattern) != nil
    }

    public enum ClientBooking: Equatable, Sendable {
        case existingCode(String)
        case newCode(code: String, name: String)
        case decideInReview
    }

    /// Adds a client project from plain words, and books it to a code when asked.
    public static func addingClient(name: String, words: [String],
                                    bookTo: ClientBooking,
                                    projects: [ProjectDefinition],
                                    codes: [TimeCode],
                                    advancedPatterns: [String] = []) -> (projects: [ProjectDefinition], codes: [TimeCode]) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return (projects, codes) }
        var inputWords = words.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        if inputWords.isEmpty { inputWords = [trimmedName] }
        var patterns = inputWords.compactMap { plainPattern(for: $0) }
        for pattern in advancedPatterns {
            let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, !patterns.contains(trimmed) { patterns.append(trimmed) }
        }

        var updatedProjects = projects
        if let index = updatedProjects.firstIndex(where: { $0.name == trimmedName }) {
            for pattern in patterns where !updatedProjects[index].patterns.contains(pattern) {
                updatedProjects[index].patterns.append(pattern)
            }
        } else {
            updatedProjects.append(ProjectDefinition(name: trimmedName, patterns: patterns))
        }

        var updatedCodes = codes
        switch bookTo {
        case .existingCode(let raw):
            let code = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let index = updatedCodes.firstIndex(where: { $0.code == code }) {
                if !updatedCodes[index].projects.contains(trimmedName) {
                    updatedCodes[index].projects.append(trimmedName)
                }
            }
        case .newCode(let rawCode, let rawName):
            let code = rawCode.trimmingCharacters(in: .whitespacesAndNewlines)
            let codeName = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !code.isEmpty, !updatedCodes.contains(where: { $0.code == code }) {
                updatedCodes.append(TimeCode(code: code, name: codeName.isEmpty ? trimmedName : codeName,
                                             details: "", projects: [trimmedName], active: true))
            }
        case .decideInReview:
            break
        }
        return (updatedProjects, updatedCodes)
    }

    /// Old name to new for the projects renamed in `updated`, which holds the items of `previous`
    /// in the same places, with any new ones after them.
    public static func projectRenames(from previous: [ProjectDefinition],
                                      to updated: [ProjectDefinition]) -> [String: String] {
        guard updated.count >= previous.count else { return [:] }
        var renames: [String: String] = [:]
        for (old, new) in zip(previous, updated) where old.name != new.name {
            renames[old.name] = new.name
        }
        return renames
    }

    public static func repoProjects(from results: [DayResult]) -> [RepoProjectSuggestion] {
        struct Entry {
            var total: TimeInterval
            var lastSeen: DayKey
        }
        var entries: [String: Entry] = [:]
        for result in results {
            for allocation in result.allocations {
                guard let project = allocation.project, project.hasPrefix("repo:") else { continue }
                if var entry = entries[project] {
                    entry.total += allocation.duration
                    if result.day > entry.lastSeen { entry.lastSeen = result.day }
                    entries[project] = entry
                } else {
                    entries[project] = Entry(total: allocation.duration, lastSeen: result.day)
                }
            }
        }
        return entries.map { project, entry in
            let name = String(project.dropFirst("repo:".count))
            return RepoProjectSuggestion(project: project, name: name, lastSeen: entry.lastSeen, total: entry.total)
        }.sorted { a, b in
            if a.lastSeen != b.lastSeen { return a.lastSeen > b.lastSeen }
            return a.project < b.project
        }
    }

    public static func folderPattern(forRepo project: String) -> String? {
        let name = project.hasPrefix("repo:") ? String(project.dropFirst("repo:".count)) : project
        guard !name.isEmpty else { return nil }
        let escaped = NSRegularExpression.escapedPattern(for: name)
        return "(^|[/\\\\])\(escaped)([/\\\\]|$)"
    }

    /// Adds a pattern for a `repo:` folder to a saved project, creating it if needed.
    public static func adding(repo: String, to target: String, projects: [ProjectDefinition]) -> [ProjectDefinition] {
        let name = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let pattern = folderPattern(forRepo: repo) else { return projects }
        var result = projects
        if let index = result.firstIndex(where: { $0.name == name }) {
            var project = result[index]
            if !project.patterns.contains(pattern) {
                project.patterns.append(pattern)
            }
            result[index] = project
        } else {
            result.append(ProjectDefinition(name: name, patterns: [pattern]))
        }
        return result
    }

    /// "Not work" maps the folder to the Private project, which the engine does not count.
    public static func markNotWork(repo: String, projects: [ProjectDefinition]) -> [ProjectDefinition] {
        adding(repo: repo, to: "Private", projects: projects)
    }
}
