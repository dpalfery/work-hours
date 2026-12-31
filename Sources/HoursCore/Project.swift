import Foundation

/// A project and the regular expressions (case-insensitive) that recognise it in a path, remote URL or title.
public struct ProjectDefinition: Codable, Sendable, Hashable, Identifiable {
    public var name: String
    public var patterns: [String]
    public var id: String { name }

    public init(name: String, patterns: [String]) {
        self.name = name
        self.patterns = patterns
    }
}

/// Finds the project for a piece of text. The first definition that matches wins.
public struct ProjectMatcher: Sendable {
    public let definitions: [ProjectDefinition]
    /// Folders whose immediate children are repositories, with `~` for the home folder.
    public let codeFolders: [String]
    private let homePath: String?
    private let compiled: [(name: String, patterns: [NSRegularExpression])]

    public init(_ definitions: [ProjectDefinition] = [],
                codeFolders: [String] = SourcesConfig.defaultCodeFolders,
                home: URL? = nil) {
        self.definitions = definitions
        self.codeFolders = codeFolders
        self.homePath = home?.standardizedFileURL.path
        // A pattern that does not compile is skipped; the projects screen validates before saving.
        compiled = definitions.map { d in
            (d.name, d.patterns.compactMap { try? NSRegularExpression(pattern: $0, options: .caseInsensitive) })
        }
    }

    public func project(in text: String) -> String? {
        guard !text.isEmpty else { return nil }
        let all = NSRange(text.startIndex..., in: text)
        return compiled.first { $0.patterns.contains { $0.firstMatch(in: text, range: all) != nil } }?.name
    }

    /// Scratch folders say nothing about the project.
    public static func isNeutral(_ path: String) -> Bool {
        path.range(of: #"scratch|/private/tmp|/tmp/|/var/folders"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// Project for a working folder: a matching definition, else `repo:<name>` for a folder inside
    /// one of `codeFolders`, else nil. Returns nil for neutral folders.
    public func project(forFolder path: String) -> String? {
        guard !path.isEmpty, !Self.isNeutral(path) else { return nil }
        if let known = project(in: path.hasSuffix("/") ? path : path + "/") { return known }
        guard let name = repoName(in: path) else { return nil }
        return "repo:" + name
    }

    /// The project a `{project}` in a path stands for: project words first, then the folder's own name.
    public func project(for match: PathPattern.Match) -> String? {
        if let text = match.projectText, let known = project(in: text) { return known }
        guard let folder = match.projectFolder else { return nil }
        return project(in: folder) ?? folder
    }

    private func repoName(in path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard !parts.isEmpty else { return nil }
        var best: (count: Int, next: String)?
        for rawFolder in codeFolders {
            let trimmed = rawFolder.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let folderParts: [String]
            if trimmed == "~" {
                guard let homePath else { continue }
                folderParts = homePath.split(separator: "/").map(String.init)
            } else if trimmed.hasPrefix("~/") {
                let rest = trimmed.dropFirst(2).split(separator: "/").map(String.init)
                if let homePath {
                    folderParts = homePath.split(separator: "/").map(String.init) + rest
                } else {
                    if let (end, count) = Self.suffixMatch(rest, in: parts), end < parts.count - 1 {
                        let next = parts[end + 1]
                        if best == nil || count > best!.count { best = (count, next) }
                    }
                    continue
                }
            } else {
                folderParts = trimmed.split(separator: "/").map(String.init)
            }
            guard !folderParts.isEmpty, parts.count > folderParts.count else { continue }
            guard Array(parts.prefix(folderParts.count)) == folderParts else { continue }
            let next = parts[folderParts.count]
            if best == nil || folderParts.count > best!.count {
                best = (folderParts.count, next)
            }
        }
        guard let best else { return nil }
        return best.next.isEmpty ? nil : best.next
    }

    private static func suffixMatch(_ suffix: [String], in parts: [String]) -> (end: Int, count: Int)? {
        guard !suffix.isEmpty, parts.count >= suffix.count else { return nil }
        for end in stride(from: parts.count - 1, through: suffix.count - 1, by: -1) {
            let start = end - suffix.count + 1
            if Array(parts[start...end]) == suffix { return (end, suffix.count) }
        }
        return nil
    }
}
