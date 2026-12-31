import Foundation
import HoursCore

/// Reads call transcripts in a configured folder. Two transcripts in the same folder that cover
/// the same minutes count once, as their union.
public struct TranscriptReader: EvidenceReader {
    public let name: String
    private let source: TranscriptSource
    private let datalessCheck: @Sendable (URL) -> Bool

    public init(source: TranscriptSource) {
        self.name = source.name
        self.source = source
        self.datalessCheck = NotesSupport.isDataless
    }

    init(source: TranscriptSource, datalessCheck: @escaping @Sendable (URL) -> Bool) {
        self.name = source.name
        self.source = source
        self.datalessCheck = datalessCheck
    }

    private struct Candidate {
        var start: Date
        var end: Date
        var kind: Evidence.Kind
        var key: String
        var hasID: Bool
        var title: String?
        var source: String
        var sources: Set<String>
    }

    public func read(_ interval: DateInterval, context: ReaderContext) throws -> ReaderResult {
        let pattern = PathPattern(source.path)
        guard pattern.isValid else {
            return ReaderResult(evidence: [], note: "0 call segments; 0 transcripts without times",
                                warnings: ["The path for \(name) is not valid."],
                                stats: SourceRunStats())
        }
        guard let folder = pattern.baseFolder(home: context.home),
              FileManager.default.fileExists(atPath: folder.path) else {
            throw ReaderError.notInstalled(name)
        }
        var warnings: [String] = []
        var untimed = 0
        var evidence: [Evidence] = []
        let matches = pattern.matchFiles(in: context.home)
        var groups: [String: [PathPattern.Match]] = [:]
        for match in matches {
            let key = match.url.deletingLastPathComponent().standardizedFileURL.path
            groups[key, default: []].append(match)
        }

        for groupKey in groups.keys.sorted() {
            let group = (groups[groupKey] ?? []).sorted { $0.relativePath < $1.relativePath }
            guard let first = group.first else { continue }
            let project = context.matcher.project(for: first)
            var candidates: [Candidate] = []

            for match in group {
                let file = match.url
                guard let text = NotesSupport.readText(
                    file, datalessCheck: datalessCheck, warnings: &warnings,
                    datalessWarning: "Skipped a call transcript that is not downloaded",
                    unreadableWarning: "Skipped an unreadable call transcript"
                ) else { continue }
                guard let front = NotesSupport.frontMatter(text),
                      let day = NotesSupport.day(for: match, front: front.fields,
                                                 dateField: source.dateField, calendar: context.calendar) else {
                    warnings.append("Skipped a call transcript with no valid date")
                    continue
                }
                let identifier = front.fields[source.idField.lowercased()]?
                    .trimmingCharacters(in: .whitespaces) ?? ""
                let hasID = !identifier.isEmpty
                let key = hasID ? identifier : match.relativePath
                let title = NotesSupport.truncate(front.fields[source.titleField.lowercased()] ?? "")

                var clocks: [Int] = []
                let timeRegex = /\((\d{1,2}):(\d{2})(?::\d{2})?\):/
                for rawLine in front.body {
                    let line = rawLine.trimmingCharacters(in: .whitespaces)
                    if line.isEmpty { continue }
                    if let timeMatch = line.firstMatch(of: timeRegex) {
                        guard let hour = Int(timeMatch.1), let minute = Int(timeMatch.2),
                              (0...23).contains(hour), (0...59).contains(minute) else {
                            warnings.append("Skipped a call transcript line with an invalid time")
                            continue
                        }
                        clocks.append(hour * 60 + minute)
                    } else if line.hasPrefix("**") {
                        warnings.append("Skipped a call transcript line without a time")
                    }
                }
                guard !clocks.isEmpty else {
                    untimed += 1
                    continue
                }

                var entries: [(absolute: Int, clock: Int)] = []
                var dayOffset = 0
                var previousClock: Int?
                for clock in clocks {
                    var offset = dayOffset
                    if let previousClock, clock < previousClock {
                        let wrapped = clock + 1440 - previousClock
                        if wrapped > 0 && wrapped <= 720 { offset += 1 }
                    }
                    let absolute = offset * 1440 + clock
                    entries.append((absolute, clock))
                    dayOffset = offset
                    previousClock = clock
                }

                var stretches: [(start: Int, end: Int, tail: Bool)] = []
                var startAbs = entries[0].absolute
                var previousAbs = entries[0].absolute
                var previousClockInStretch = entries[0].clock
                var tail = false
                for entry in entries.dropFirst() {
                    let gap = entry.absolute - previousAbs
                    let backwards = entry.clock < previousClockInStretch
                    if gap >= 6 || backwards || gap < 0 {
                        stretches.append((startAbs, previousAbs + 1, tail))
                        startAbs = entry.absolute
                        if gap >= 10 { tail = true }
                    }
                    previousAbs = entry.absolute
                    previousClockInStretch = entry.clock
                }
                stretches.append((startAbs, previousAbs + 1, tail))

                for stretch in stretches {
                    guard let start = NotesSupport.date(for: day, absoluteMinute: stretch.start, calendar: context.calendar),
                          let end = NotesSupport.date(for: day, absoluteMinute: stretch.end, calendar: context.calendar) else {
                        warnings.append("Skipped a call transcript segment with an invalid time")
                        continue
                    }
                    candidates.append(Candidate(start: start, end: end, kind: stretch.tail ? .callTail : .call,
                                                key: key, hasID: hasID, title: title,
                                                source: match.relativePath, sources: [match.relativePath]))
                }
            }

            let sorted = candidates.sorted { a, b in
                if a.start != b.start { return a.start < b.start }
                if a.end != b.end { return a.end > b.end }
                if a.kind != b.kind { return a.kind == .call }
                if a.key != b.key { return a.key < b.key }
                return (a.title ?? "") < (b.title ?? "")
            }
            var merged: [Candidate] = []
            for candidate in sorted {
                if let index = merged.indices.last {
                    let coversSameMinutes = candidate.start < merged[index].end
                    let touchesSameCall = candidate.start == merged[index].end && candidate.key == merged[index].key
                    if (coversSameMinutes || touchesSameCall) && !merged[index].sources.contains(candidate.source) {
                        merged[index].end = max(merged[index].end, candidate.end)
                        merged[index].sources.insert(candidate.source)
                        if candidate.kind == .call || merged[index].kind == .call {
                            merged[index].kind = .call
                        }
                        if !merged[index].hasID && candidate.hasID {
                            merged[index].key = candidate.key
                            merged[index].hasID = true
                        }
                        if merged[index].title == nil { merged[index].title = candidate.title }
                        continue
                    }
                }
                merged.append(candidate)
            }

            for item in merged where NotesSupport.overlaps(item.start, item.end, interval) {
                let id = Evidence.id(item.kind, item.key, String(Int(item.start.timeIntervalSince1970)))
                evidence.append(Evidence(id: id, kind: item.kind, start: item.start, end: item.end,
                                         project: project, machine: context.machine, localDetail: item.title))
            }
        }

        evidence.sort { a, b in
            if a.start != b.start { return a.start < b.start }
            if a.end != b.end { return a.end < b.end }
            if a.kind != b.kind { return a.kind.rawValue < b.kind.rawValue }
            return a.id < b.id
        }
        let note = "\(evidence.count) call segments; \(untimed) transcripts without times"
        var skipped = Array(Set(warnings)).sorted()
        if untimed > 0 { skipped.append("\(untimed) transcripts without times") }
        return ReaderResult(evidence: evidence, note: note, warnings: warnings,
                            stats: SourceRunStats(filesMatched: matches.count,
                                                  timedEntries: evidence.count, skipped: skipped))
    }
}
