import Darwin
import Foundation
import HoursCore

/// Shared helpers for the notes readers. Everything here is read-only and never logs file contents.
enum NotesSupport {
    struct LocalDay {
        let year: Int
        let month: Int
        let day: Int
        let key: String
    }

    struct TimeRange {
        let start: Int
        let end: Int
    }

    static func isDataless(_ url: URL) -> Bool {
        url.withUnsafeFileSystemRepresentation { path in
            guard let path else { return false }
            var info = stat()
            guard lstat(path, &info) == 0 else { return false }
            return (info.st_flags & UInt32(0x4000_0000)) != 0
        }
    }

    static func readText(_ url: URL, datalessCheck: (URL) -> Bool,
                         warnings: inout [String], datalessWarning: String, unreadableWarning: String) -> String? {
        if datalessCheck(url) {
            warnings.append(datalessWarning)
            return nil
        }
        do {
            let data = try Data(contentsOf: url)
            return String(decoding: data, as: UTF8.self)
        } catch {
            warnings.append(unreadableWarning)
            return nil
        }
    }

    static func splitLines(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n")
    }

    static func parseDay(_ text: String, calendar: Calendar) -> LocalDay? {
        let parts = text.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              let date = calendar.date(from: DateComponents(year: year, month: month, day: day)) else {
            return nil
        }
        let check = calendar.dateComponents([.year, .month, .day], from: date)
        guard check.year == year, check.month == month, check.day == day else { return nil }
        return LocalDay(year: year, month: month, day: day,
                        key: String(format: "%04d-%02d-%02d", year, month, day))
    }

    /// A local wall-clock time on a day, where `absoluteMinute` is minutes from that day's midnight.
    static func date(for day: LocalDay, absoluteMinute: Int, calendar: Calendar) -> Date? {
        let dayOffset = absoluteMinute / 1440
        let minuteInDay = ((absoluteMinute % 1440) + 1440) % 1440
        guard let base = calendar.date(from: DateComponents(year: day.year, month: day.month, day: day.day)),
              let shifted = calendar.date(byAdding: .day, value: dayOffset, to: base) else { return nil }
        let parts = calendar.dateComponents([.year, .month, .day], from: shifted)
        return calendar.date(from: DateComponents(year: parts.year, month: parts.month, day: parts.day,
                                                 hour: minuteInDay / 60, minute: minuteInDay % 60))
    }

    static func truncate(_ text: String, to limit: Int = 80) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(limit))
    }

    static func overlaps(_ start: Date, _ end: Date, _ interval: DateInterval) -> Bool {
        start < interval.end && end > interval.start
    }

    static func day(for match: PathPattern.Match, front: [String: String]?,
                    dateField: String, calendar: Calendar) -> LocalDay? {
        if let date = match.date {
            return parseDay(date, calendar: calendar)
        }
        guard let raw = front?[dateField.lowercased()] else { return nil }
        return parseDay(String(raw.prefix(10)), calendar: calendar)
    }

    // MARK: Markdown headings

    struct Heading {
        let level: Int
        let title: String
    }

    static func heading(_ line: String) -> Heading? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("#") else { return nil }
        let hashes = trimmed.prefix { $0 == "#" }
        let rest = trimmed.dropFirst(hashes.count)
        guard rest.hasPrefix(" ") || rest.hasPrefix("\t") else { return nil }
        var title = rest.trimmingCharacters(in: .whitespaces)
        while title.hasSuffix("#") { title.removeLast() }
        title = title.trimmingCharacters(in: .whitespaces)
        return Heading(level: hashes.count, title: title)
    }

    static func section(in lines: [String], headingMatches: (String) -> Bool) -> [String]? {
        var level: Int?
        var body: [String] = []
        for line in lines {
            if let h = heading(line) {
                if let current = level {
                    if h.level <= current { break }
                } else if headingMatches(h.title) {
                    level = h.level
                    continue
                }
            }
            if level != nil { body.append(line) }
        }
        return level == nil ? nil : body
    }

    /// Heading text, with `*` matching any part of the heading. Case is ignored.
    static func headingMatches(_ title: String, pattern: String) -> Bool {
        let trimmed = pattern.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        let pieces = trimmed.components(separatedBy: "*")
            .map { NSRegularExpression.escapedPattern(for: $0) }
        let regexText = "^" + pieces.joined(separator: ".*") + "$"
        guard let regex = try? NSRegularExpression(pattern: regexText, options: [.caseInsensitive]) else {
            return title.caseInsensitiveCompare(trimmed) == .orderedSame
        }
        let range = NSRange(title.startIndex..., in: title)
        return regex.firstMatch(in: title, options: [], range: range) != nil
    }

    /// Values of bold fields such as `**Project:** LARK`, in the order they appear.
    static func fieldValues(in text: String, fields: [String]) -> [String] {
        let names = fields.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !names.isEmpty else { return [] }
        let alternatives = names.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        let pattern = "(?i)\\*\\*\\s*(" + alternatives + ")\\s*:?\\s*\\*\\*\\s*:?[ \\t]*([^\\r\\n]*)"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let full = NSRange(text.startIndex..., in: text)
        var values: [String] = []
        for match in regex.matches(in: text, options: [], range: full) {
            let range = match.range(at: 2)
            guard range.location != NSNotFound, let swiftRange = Range(range, in: text) else { continue }
            values.append(String(text[swiftRange]).trimmingCharacters(in: .whitespaces))
        }
        return values
    }

    // MARK: Times

    /// Finds a time range. When `prefixLimit` is set, only that many characters are searched.
    static func timeRangeMatch(in text: String, prefixLimit: Int? = nil) -> (range: TimeRange, upperBound: String.Index)? {
        let haystack: Substring
        if let prefixLimit, text.count > prefixLimit {
            haystack = text.prefix(prefixLimit)
        } else {
            haystack = text[...]
        }
        let regex = /(?i)(\d{1,2})(?::(\d{2}))?\s*(AM|PM)?\s*[-–—−]\s*(\d{1,2})(?::(\d{2}))?\s*(AM|PM)?/
        guard let match = haystack.firstMatch(of: regex),
              let h1 = Int(match.1), let h2 = Int(match.4) else { return nil }
        // "D1–6" is not a time: at least one side needs minutes or AM/PM.
        guard match.2 != nil || match.3 != nil || match.5 != nil || match.6 != nil else { return nil }
        let m1 = match.2.flatMap { Int($0) } ?? 0
        let m2 = match.5.flatMap { Int($0) } ?? 0
        let ap1 = match.3.map { String($0).uppercased() }
        let ap2 = match.6.map { String($0).uppercased() }
        guard var start = clock(h1, m1, ap1, fallback: ap2),
              var end = clock(h2, m2, ap2, fallback: ap1) else { return nil }
        if start > end {
            switch (ap1, ap2) {
            case (nil, nil):  // "12:30–1:00" passes noon, "23:00–00:30" passes midnight.
                end += start < end + 720 ? 720 : 1440
            case (_, nil):  // "11:30 AM–1:00", "11 PM–1:00"
                end += 720
            case (nil, _):  // "11–1 PM", "11:30–12:30 AM"
                start -= 720
                if start < 0 { start += 1440; end += 1440 }
            default:  // "11 PM–1 AM"
                end += 1440
            }
        }
        guard start >= 0, start < end, end - start <= 240 else { return nil }
        return (TimeRange(start: start, end: end), match.range.upperBound)
    }

    private static func clock(_ hour: Int, _ minute: Int, _ meridiem: String?, fallback: String?) -> Int? {
        guard (0...59).contains(minute) else { return nil }
        let mer = meridiem ?? fallback
        var h = hour
        if let mer {
            guard (1...12).contains(hour) else { return nil }
            if mer == "PM" && h < 12 { h += 12 }
            if mer == "AM" && h == 12 { h = 0 }
        } else {
            guard (0...24).contains(hour) else { return nil }
            if hour == 24 && minute != 0 { return nil }
        }
        return h * 60 + minute
    }

    /// The text after a matched time range, with a leading dash and bold markers removed.
    static func title(afterRangeIn text: String, upperBound: String.Index) -> String {
        var rest = String(text[upperBound...]).trimmingCharacters(in: .whitespaces)
        if let first = rest.first, "—–-−".contains(first) {
            rest.removeFirst()
            rest = rest.trimmingCharacters(in: .whitespaces)
        }
        rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: "*"))
        return rest.trimmingCharacters(in: .whitespaces)
    }

    // MARK: Front matter

    static func frontMatter(_ text: String) -> (fields: [String: String], body: [String])? {
        let lines = splitLines(text)
        guard !lines.isEmpty else { return nil }
        if lines[0].trimmingCharacters(in: .whitespaces) == "---" {
            guard let close = lines.indices.dropFirst().first(where: {
                lines[$0].trimmingCharacters(in: .whitespaces) == "---"
            }) else { return nil }
            var fields: [String: String] = [:]
            if close > 1 {
                for i in 1..<close {
                    if let kv = keyValue(lines[i]) { fields[kv.key] = kv.value }
                }
            }
            let body = close + 1 < lines.count ? Array(lines[(close + 1)...]) : []
            return (fields, body)
        }
        var fields: [String: String] = [:]
        var index = 0
        while index < lines.count {
            let trimmed = lines[index].trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { break }
            guard let kv = keyValue(lines[index]) else { break }
            fields[kv.key] = kv.value
            index += 1
        }
        let body = index < lines.count ? Array(lines[index...]) : []
        return (fields, body)
    }

    private static func keyValue(_ line: String) -> (key: String, value: String)? {
        guard let colon = line.firstIndex(of: ":") else { return nil }
        let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
        guard !key.isEmpty, key.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else {
            return nil
        }
        var value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        if value.count >= 2 {
            if (value.hasPrefix("\"") && value.hasSuffix("\"")) || (value.hasPrefix("'") && value.hasSuffix("'")) {
                value = String(value.dropFirst().dropLast())
            }
        }
        return (key, value)
    }
}
