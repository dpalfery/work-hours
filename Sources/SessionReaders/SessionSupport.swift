import Darwin
import Foundation
import HoursCore

/// Parses the ISO strings and numeric timestamps used by the AI tools.
struct TimestampParser {
    private let fractional: ISO8601DateFormatter
    private let plain: ISO8601DateFormatter

    init() {
        fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
    }

    func date(from value: Any?) -> Date? {
        if let string = value as? String { return date(fromISO: string) }
        if let number = value as? NSNumber { return date(fromNumber: number.doubleValue) }
        return nil
    }

    func date(fromISO string: String) -> Date? {
        if let fast = Self.fastISO(string) { return fast }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if let date = fractional.date(from: trimmed) { return date }
        if let date = plain.date(from: trimmed) { return date }
        if let number = Double(trimmed) { return date(fromNumber: number) }
        return nil
    }

    /// Parses the common `YYYY-MM-DDTHH:MM:SS(.fff)?Z` form without a formatter.
    private static func fastISO(_ string: String) -> Date? {
        let count = string.utf8.count
        guard count >= 20, count <= 32 else { return nil }
        var result: Date?
        string.utf8.withContiguousStorageIfAvailable { buffer in
            result = Self.fastISO(buffer, count: count)
        }
        return result
    }

    private static func fastISO(_ buffer: UnsafeBufferPointer<UInt8>, count: Int) -> Date? {
        guard let base = buffer.baseAddress, buffer.count >= count else { return nil }
        guard base[4] == 0x2D, base[7] == 0x2D, base[10] == 0x54,
              base[13] == 0x3A, base[16] == 0x3A,
              base[count - 1] == 0x5A else { return nil }

        var fractionValue = 0.0
        if count > 20 {
            guard base[19] == 0x2E, count >= 22 else { return nil }
            var digitsValue: UInt64 = 0
            var divisor = 1.0
            for index in 20..<(count - 1) {
                let value = base[index]
                guard value >= 0x30, value <= 0x39 else { return nil }
                digitsValue = digitsValue * 10 + UInt64(value - 0x30)
                divisor *= 10
            }
            fractionValue = Double(digitsValue) / divisor
        }

        guard let year = digits(base, 0, 4), let month = digits(base, 5, 2),
              let day = digits(base, 8, 2), let hour = digits(base, 11, 2),
              let minute = digits(base, 14, 2), let second = digits(base, 17, 2),
              (1...12).contains(month), hour < 24, minute < 60, second < 60,
              day >= 1, day <= daysInMonth(year, month) else { return nil }

        let days = daysFromCivil(year, month, day)
        let seconds = days * 86_400 + hour * 3_600 + minute * 60 + second
        return Date(timeIntervalSince1970: Double(seconds) + fractionValue)
    }

    private static func digits(_ base: UnsafePointer<UInt8>, _ start: Int, _ count: Int) -> Int? {
        var value = 0
        for offset in 0..<count {
            let byte = base[start + offset]
            guard byte >= 0x30, byte <= 0x39 else { return nil }
            value = value * 10 + Int(byte - 0x30)
        }
        return value
    }

    private static func daysInMonth(_ year: Int, _ month: Int) -> Int {
        switch month {
        case 2:
            let leap = (year % 4 == 0 && year % 100 != 0) || year % 400 == 0
            return leap ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    private static func daysFromCivil(_ year: Int, _ month: Int, _ day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let adjustedMonth = month + (month > 2 ? -3 : 9)
        let doy = (153 * adjustedMonth + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    func date(fromNumber number: Double) -> Date? {
        guard number.isFinite, number > 0 else { return nil }
        if number >= 1e11 {
            return Date(timeIntervalSince1970: number / 1000)
        }
        return Date(timeIntervalSince1970: number)
    }
}

/// A line of bytes inside a mapped file, valid only during the callback that hands it out.
struct ByteLine {
    let base: UnsafePointer<UInt8>
    let count: Int

    var string: String {
        String(decoding: UnsafeBufferPointer(start: base, count: count), as: UTF8.self)
    }

    var isBlank: Bool {
        var index = 0
        while index < count {
            switch base[index] {
            case 0x20, 0x09, 0x0A, 0x0B, 0x0C, 0x0D: index += 1
            default: return false
            }
        }
        return true
    }
}

/// Memory-mapped line access: newlines are found with `memchr` over the mapped bytes.
enum Bytes {
    static func withMappedFile<T>(at url: URL, _ body: (UnsafeBufferPointer<UInt8>) throws -> T) throws -> T {
        let data = try Data(contentsOf: url, options: [.mappedIfSafe])
        return try data.withUnsafeBytes { raw in
            try body(raw.bindMemory(to: UInt8.self))
        }
    }

    static func forEachLine(in buffer: UnsafeBufferPointer<UInt8>, _ body: (ByteLine) throws -> Void) rethrows {
        guard let base = buffer.baseAddress, buffer.count > 0 else { return }
        let count = buffer.count
        var start = 0
        while start < count {
            let remaining = count - start
            let end: Int
            let next: Int
            if let found = memchr(base + start, 0x0A, remaining) {
                let pointer = UnsafeRawPointer(found).assumingMemoryBound(to: UInt8.self)
                end = Int(bitPattern: pointer) - Int(bitPattern: base)
                next = end + 1
            } else {
                end = count
                next = count
            }
            var lineEnd = end
            if lineEnd > start, base[lineEnd - 1] == 0x0D { lineEnd -= 1 }
            try body(ByteLine(base: base + start, count: lineEnd - start))
            start = next
        }
    }
}

/// Streaming JSONL access: one line at a time, never the whole file as JSON.
enum JSONL {
    static func forEachLine(at url: URL, _ body: (String) -> Void) throws {
        try Bytes.withMappedFile(at: url) { buffer in
            Bytes.forEachLine(in: buffer) { line in
                body(line.string)
            }
        }
    }

    static func object(from line: String) -> [String: Any]? {
        guard !line.isEmpty, let data = line.data(using: .utf8),
              let value = try? JSONSerialization.jsonObject(with: data),
              let object = value as? [String: Any] else { return nil }
        return object
    }

    static func isBlank(_ line: String) -> Bool {
        line.trimmingCharacters(in: .whitespaces).isEmpty
    }
}

/// Small file helpers shared by the session readers.
enum Files {
    static func modificationDate(_ url: URL) -> Date? {
        try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
    }

    static func isRegularFile(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) ?? false
    }

    static func children(of url: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
    }

    static func recursiveFiles(in root: URL, extension ext: String) -> [URL] {
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        var result: [URL] = []
        for case let url as URL in enumerator where url.pathExtension == ext {
            result.append(url)
        }
        return result
    }

    /// A file last modified before the interval starts cannot hold activity inside it.
    static func recent(_ url: URL, from start: Date) -> Bool {
        guard let modified = modificationDate(url) else { return true }
        return modified >= start
    }

    static func readText(_ url: URL) -> String? {
        if let string = try? String(contentsOf: url, encoding: .utf8) { return string }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}

/// Counts the projects named by paths in a session's text, for a neutral or unknown working folder.
struct MentionCounter {
    private let matcher: ProjectMatcher
    private let regex: NSRegularExpression?
    private var counts: [String: Int] = [:]
    private var total = 0

    init(matcher: ProjectMatcher) {
        self.matcher = matcher
        let oneDrive = #"OneDrive(?:-| - )[^/"'\\\n]+/"#
        var folders: [String] = []
        for raw in matcher.codeFolders {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed != "~" else { continue }
            if trimmed.hasPrefix("~/") {
                let rest = trimmed.dropFirst(2).split(separator: "/").map(String.init)
                guard !rest.isEmpty else { continue }
                let escaped = rest.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "/")
                folders.append("/" + escaped + "/")
            } else if trimmed.hasPrefix("/") {
                let parts = trimmed.split(separator: "/").map { NSRegularExpression.escapedPattern(for: String($0)) }
                guard !parts.isEmpty else { continue }
                folders.append("/" + parts.joined(separator: "/") + "/")
            }
        }
        let prefixes = ([oneDrive] + folders).filter { !$0.isEmpty }
        let group = "(?:" + prefixes.joined(separator: "|") + ")"
        let pattern = group + #"(?:(?!"# + group + #")[^"'\\\n]){3,80}"#
        regex = try? NSRegularExpression(pattern: pattern)
    }

    mutating func add(_ text: String) {
        guard let regex, !text.isEmpty else { return }
        let normalized = text.replacingOccurrences(of: "\\/", with: "/")
        let full = NSRange(normalized.startIndex..., in: normalized)
        var paths: [String] = []
        regex.enumerateMatches(in: normalized, range: full) { match, _, _ in
            guard let match, let range = Range(match.range, in: normalized) else { return }
            paths.append(String(normalized[range]))
        }
        for path in paths {
            guard let project = matcher.project(in: path) else { continue }
            counts[project, default: 0] += 1
            total += 1
        }
    }

    /// The most mentioned project, when it has at least 3 mentions and 60% of the matched paths.
    var project: String? {
        guard total > 0,
              let best = counts.sorted(by: {
                  $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key
              }).first,
              best.value >= 3,
              Double(best.value) >= 0.6 * Double(total) else { return nil }
        return best.key
    }
}

/// Resolves a session folder to a project, falling back to the session's path mentions.
struct SessionResolver {
    let matcher: ProjectMatcher
    let mentionProject: String?

    func project(forFolder folder: String?) -> String? {
        if let folder, let project = matcher.project(forFolder: folder) { return project }
        return mentionProject
    }
}

/// Folders that only hold agent test runs, rather than a person's own work.
enum SessionFolders {
    static func isAgentTemp(_ path: String) -> Bool {
        guard !path.isEmpty else { return false }
        let trimmed = path.hasSuffix("/") ? String(path.dropLast()) : path
        let prefixes = ["/tmp", "/private/tmp", "/var/folders", "/private/var/folders"]
        for prefix in prefixes where trimmed == prefix || trimmed.hasPrefix(prefix + "/") {
            return true
        }
        return false
    }
}

/// Builds evidence for one tool, deduplicating by ID and sorting by time.
struct EvidenceBuilder {
    private struct AgentKey: Hashable {
        let project: String
        let bucket: Int64
    }

    let tool: String
    let machine: String
    let interval: DateInterval
    private var byID: [String: Evidence] = [:]
    private var agentIDs: [AgentKey: String] = [:]

    init(tool: String, context: ReaderContext, interval: DateInterval) {
        self.tool = tool
        machine = context.machine
        self.interval = interval
    }

    func contains(_ date: Date) -> Bool {
        date >= interval.start && date < interval.end
    }

    mutating func prompt(at date: Date, project: String?, key: String? = nil, text: String? = nil) {
        guard contains(date) else { return }
        let messageKey = key.flatMap { $0.isEmpty ? nil : $0 } ?? Self.timeKey(date)
        let id = Evidence.id(.prompt, tool, messageKey, machine)
        let detail = text.flatMap { $0.isEmpty ? nil : String($0.prefix(80)) }
        add(Evidence(id: id, kind: .prompt, start: date, project: project, machine: machine,
                     localDetail: detail))
    }

    mutating func agent(at date: Date, project: String?) {
        guard contains(date) else { return }
        let bucket = Int64((date.timeIntervalSince1970 / 300).rounded(.down)) * 300
        let projectKey = project ?? ""
        let agentKey = AgentKey(project: projectKey, bucket: bucket)
        if let existing = agentIDs[agentKey], byID[existing] != nil { return }
        let id = Evidence.id(.agentActivity, tool, projectKey, String(bucket), machine)
        agentIDs[agentKey] = id
        add(Evidence(id: id, kind: .agentActivity, start: Date(timeIntervalSince1970: Double(bucket)),
                     project: project, machine: machine))
    }

    private mutating func add(_ evidence: Evidence) {
        if byID[evidence.id] == nil { byID[evidence.id] = evidence }
    }

    var evidence: [Evidence] {
        Self.sorted(Array(byID.values))
    }

    static func sorted(_ list: [Evidence]) -> [Evidence] {
        list.sorted {
            if $0.start != $1.start { return $0.start < $1.start }
            let left = $0.project ?? ""
            let right = $1.project ?? ""
            if left != right { return left < right }
            return $0.id < $1.id
        }
    }

    static func timeKey(_ date: Date) -> String {
        String(Int64((date.timeIntervalSince1970 * 1000).rounded()))
    }
}
