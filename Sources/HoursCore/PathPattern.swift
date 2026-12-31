import Darwin
import Foundation

/// A plain path pattern with only `~`, `*`, `{project}` and `{date}`. Paths never leave the home
/// folder through `..`, and symbolic links are never followed.
public struct PathPattern: Sendable, Equatable {
    public let text: String

    public init(_ text: String) {
        self.text = text
    }

    public struct Match: Sendable, Equatable {
        public let url: URL
        public let projectFolder: String?
        public let projectText: String?
        public let date: String?
        /// Path relative to the fixed folder the pattern starts from, for stable IDs.
        public let relativePath: String

        public init(url: URL, projectFolder: String? = nil, projectText: String? = nil,
                    date: String? = nil, relativePath: String) {
            self.url = url
            self.projectFolder = projectFolder
            self.projectText = projectText
            self.date = date
            self.relativePath = relativePath
        }
    }

    private enum Token {
        case project
        case date
    }

    private struct Segment {
        let text: String
        let tokens: [Token]
        var hasPlaceholder: Bool { !tokens.isEmpty }
        var hasWildcard: Bool { text.contains("*") || hasPlaceholder }
    }

    /// A plain-English problem with the pattern, or nil when it is valid.
    public static func problem(in text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "A path cannot be blank." }
        guard trimmed == "~" || trimmed.hasPrefix("~/") || trimmed.hasPrefix("/") else {
            return "A path must start with ~ or /."
        }
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        for part in parts {
            if part == ".." { return "A path cannot contain .." }
            var index = part.startIndex
            while index < part.endIndex {
                let character = part[index]
                if character == "{" {
                    guard let close = part[index...].firstIndex(of: "}") else {
                        return "A path has an unfinished {placeholder}."
                    }
                    let name = String(part[part.index(after: index)..<close])
                    if name != "project" && name != "date" {
                        return "A path only understands {project} and {date}."
                    }
                    index = part.index(after: close)
                } else if character == "}" {
                    return "A path has an unmatched }."
                } else {
                    index = part.index(after: index)
                }
            }
        }
        return nil
    }

    public var isValid: Bool { Self.problem(in: text) == nil }

    /// The folder a look inside starts from. For a file pattern it is the folder before the first
    /// wildcard; for a folder pattern it is the folder itself.
    public func baseFolder(home: URL, directories: Bool = false) -> URL? {
        guard let expanded = expandedPath(home: home) else { return nil }
        let all = Self.components(of: expanded)
        guard !all.isEmpty else { return URL(fileURLWithPath: "/") }
        let dynamicStart = all.firstIndex { $0.contains("*") || $0.contains("{") } ?? all.count
        let end: Int
        if directories {
            end = dynamicStart == all.count ? all.count : dynamicStart
        } else {
            end = dynamicStart == all.count ? max(0, all.count - 1) : dynamicStart
        }
        return URL(fileURLWithPath: "/" + all.prefix(end).joined(separator: "/"))
    }

    /// Matches regular files only. Symbolic links and hidden entries are not followed.
    public func matchFiles(in home: URL) -> [Match] {
        match(home: home, wantDirectories: false)
    }

    /// Matches directories only. Symbolic links and hidden entries are not followed.
    public func matchDirectories(in home: URL) -> [Match] {
        match(home: home, wantDirectories: true)
    }

    // MARK: - Internals

    private func expandedPath(home: URL) -> String? {
        guard isValid else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let homePath = home.standardizedFileURL.path
        if trimmed == "~" { return homePath }
        if trimmed.hasPrefix("~/") { return homePath + "/" + trimmed.dropFirst(2) }
        return trimmed
    }

    private static func components(of absolute: String) -> [String] {
        absolute.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
    }

    private static func segment(_ text: String) -> Segment? {
        var tokens: [Token] = []
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "{" {
                guard let close = text[index...].firstIndex(of: "}") else { return nil }
                let name = String(text[text.index(after: index)..<close])
                if name == "project" {
                    tokens.append(.project)
                } else if name == "date" {
                    tokens.append(.date)
                } else {
                    return nil
                }
                index = text.index(after: close)
            } else {
                index = text.index(after: index)
            }
        }
        return Segment(text: text, tokens: tokens)
    }

    private static func regex(for segment: Segment) -> NSRegularExpression? {
        var pattern = "^"
        var index = segment.text.startIndex
        while index < segment.text.endIndex {
            let character = segment.text[index]
            if character == "*" {
                pattern += "[^/]*"
                index = segment.text.index(after: index)
            } else if character == "{" {
                guard let close = segment.text[index...].firstIndex(of: "}") else { return nil }
                let name = String(segment.text[segment.text.index(after: index)..<close])
                pattern += name == "date" ? #"(\d{4}-\d{2}-\d{2})"# : "(.+?)"
                index = segment.text.index(after: close)
            } else {
                pattern += NSRegularExpression.escapedPattern(for: String(character))
                index = segment.text.index(after: index)
            }
        }
        pattern += "$"
        return try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }

    private struct CompiledSegment {
        let segment: Segment
        let regex: NSRegularExpression
    }

    private func match(home: URL, wantDirectories: Bool) -> [Match] {
        guard let expanded = expandedPath(home: home) else { return [] }
        let all = Self.components(of: expanded)
        guard !all.isEmpty else { return [] }
        let homeParts = Self.components(of: home.standardizedFileURL.path)
        let dynamicStart = all.firstIndex { $0.contains("*") || $0.contains("{") } ?? all.count

        let fixed: [String]
        let patternParts: [String]
        if wantDirectories {
            if dynamicStart == all.count {
                fixed = all
                patternParts = []
            } else {
                fixed = Array(all[..<dynamicStart])
                patternParts = Array(all[dynamicStart...])
            }
        } else {
            if dynamicStart == all.count {
                fixed = Array(all.dropLast())
                patternParts = [all[all.count - 1]]
            } else {
                fixed = Array(all[..<dynamicStart])
                patternParts = Array(all[dynamicStart...])
            }
        }

        let startDirectory = URL(fileURLWithPath: "/" + fixed.joined(separator: "/"))
        guard Self.isDirectoryWithoutLinks(startDirectory, homeParts: homeParts) else { return [] }

        if patternParts.isEmpty {
            return [Match(url: startDirectory, relativePath: fixed.last ?? "")]
        }

        var compiled: [CompiledSegment] = []
        for part in patternParts {
            guard let segment = Self.segment(part), let regex = Self.regex(for: segment) else { return [] }
            compiled.append(CompiledSegment(segment: segment, regex: regex))
        }

        var results: [Match] = []
        let fixedCount = fixed.count
        let homeCount = homeParts.count
        let homeText = homeParts.joined(separator: "/")

        func visit(_ entry: URL, name: String, type: mode_t, depth: Int,
                   captures: [Token: String], projectDepth: Int?, parts: [String]) {
            let compiledSegment = compiled[depth]
            let full = NSRange(name.startIndex..., in: name)
            guard let result = compiledSegment.regex.firstMatch(in: name, options: [], range: full) else { return }
            var updated = captures
            for (tokenIndex, token) in compiledSegment.segment.tokens.enumerated() {
                let range = result.range(at: tokenIndex + 1)
                guard range.location != NSNotFound, let swiftRange = Range(range, in: name) else { continue }
                if updated[token] == nil { updated[token] = String(name[swiftRange]) }
            }
            let nextParts = parts + [name]
            let nextProjectDepth = projectDepth
                ?? (compiledSegment.segment.tokens.contains(.project) ? depth : nil)
            let isLast = depth == compiled.count - 1
            if isLast {
                if wantDirectories {
                    guard type == S_IFDIR else { return }
                } else {
                    guard type == S_IFREG else { return }
                }
                let relative = nextParts.dropFirst(fixedCount).joined(separator: "/")
                let projectText = Self.projectText(parts: nextParts, endDepth: nextProjectDepth,
                                                   fixedCount: fixedCount, homeCount: homeCount,
                                                   homeText: homeText)
                results.append(Match(url: entry, projectFolder: updated[.project], projectText: projectText,
                                     date: updated[.date], relativePath: relative))
                return
            }
            guard type == S_IFDIR else { return }
            let children = (try? FileManager.default.contentsOfDirectory(atPath: entry.path))?.sorted() ?? []
            for child in children {
                if child.hasPrefix(".") { continue }
                let childURL = entry.appendingPathComponent(child)
                var info = stat()
                guard lstat(childURL.path, &info) == 0 else { continue }
                let childType = info.st_mode & S_IFMT
                if childType == S_IFLNK { continue }
                visit(childURL, name: child, type: childType, depth: depth + 1,
                      captures: updated, projectDepth: nextProjectDepth, parts: nextParts)
            }
        }

        let names = (try? FileManager.default.contentsOfDirectory(atPath: startDirectory.path))?.sorted() ?? []
        for name in names {
            if name.hasPrefix(".") { continue }
            let childURL = startDirectory.appendingPathComponent(name)
            var info = stat()
            guard lstat(childURL.path, &info) == 0 else { continue }
            let childType = info.st_mode & S_IFMT
            if childType == S_IFLNK { continue }
            visit(childURL, name: name, type: childType, depth: 0,
                  captures: [:], projectDepth: nil, parts: fixed)
        }
        return results.sorted { $0.url.path < $1.url.path }
    }

    private static func projectText(parts: [String], endDepth: Int?, fixedCount: Int,
                                    homeCount: Int, homeText: String) -> String? {
        guard let endDepth else { return nil }
        let end = min(parts.count, fixedCount + endDepth + 1)
        let prefixParts = Array(parts.prefix(end))
        let underHome = parts.count > homeCount && Array(parts.prefix(homeCount)).joined(separator: "/") == homeText
        if underHome {
            let relative = prefixParts.dropFirst(homeCount).joined(separator: "/")
            return relative + "/"
        }
        return "/" + prefixParts.joined(separator: "/") + "/"
    }

    /// True when the folder exists and no part of its path is a symbolic link. The path of the home folder itself is trusted.
    static func isDirectoryWithoutLinks(_ url: URL, home: URL) -> Bool {
        isDirectoryWithoutLinks(url, homeParts: components(of: home.standardizedFileURL.path))
    }

    private static func isDirectoryWithoutLinks(_ url: URL, homeParts: [String]) -> Bool {
        let parts = components(of: url.path)
        let checkedFrom = parts.starts(with: homeParts) ? homeParts.count : 0
        var current = ""
        for (index, part) in parts.enumerated() {
            current += "/" + part
            guard index >= checkedFrom else { continue }
            var info = stat()
            guard lstat(current, &info) == 0, info.st_mode & S_IFMT != S_IFLNK else { return false }
        }
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }
}
