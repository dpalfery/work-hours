import Foundation
import HoursCore

/// Reads timed entries from a heading section in daily notes, either as time attended (a journal)
/// or as planned meetings (a morning brief or agenda).
public struct TimelineReader: EvidenceReader {
    public let name: String
    private let source: TimelineSource
    private let datalessCheck: @Sendable (URL) -> Bool

    public init(source: TimelineSource) {
        self.name = source.name
        self.source = source
        self.datalessCheck = NotesSupport.isDataless
    }

    init(source: TimelineSource, datalessCheck: @escaping @Sendable (URL) -> Bool) {
        self.name = source.name
        self.source = source
        self.datalessCheck = datalessCheck
    }

    public func read(_ interval: DateInterval, context: ReaderContext) throws -> ReaderResult {
        let pattern = PathPattern(source.path)
        guard pattern.isValid else {
            return ReaderResult(evidence: [], note: "0 files, 0 timed entries",
                                warnings: ["The path for \(name) is not valid."],
                                stats: SourceRunStats())
        }
        guard let folder = pattern.baseFolder(home: context.home),
              FileManager.default.fileExists(atPath: folder.path) else {
            throw ReaderError.notInstalled(name)
        }
        var warnings: [String] = []
        var evidence: [Evidence] = []
        var seenIDs = Set<String>()
        var filesRead = 0
        let matches = pattern.matchFiles(in: context.home)

        for match in matches {
            let day: NotesSupport.LocalDay
            if match.date != nil {
                guard let parsed = NotesSupport.day(for: match, front: nil,
                                                   dateField: source.dateField, calendar: context.calendar) else {
                    warnings.append("Skipped a timeline file with no valid date")
                    continue
                }
                day = parsed
            } else {
                guard let text = NotesSupport.readText(
                    match.url, datalessCheck: datalessCheck, warnings: &warnings,
                    datalessWarning: "Skipped a timeline file that is not downloaded",
                    unreadableWarning: "Skipped an unreadable timeline file"
                ) else { continue }
                guard let front = NotesSupport.frontMatter(text),
                      let parsed = NotesSupport.day(for: match, front: front.fields,
                                                    dateField: source.dateField, calendar: context.calendar) else {
                    warnings.append("Skipped a timeline file with no valid date")
                    continue
                }
                day = parsed
                filesRead += 1
                parse(text: text, day: day, interval: interval, context: context,
                      warnings: &warnings, evidence: &evidence, seenIDs: &seenIDs)
                continue
            }
            guard let text = NotesSupport.readText(
                match.url, datalessCheck: datalessCheck, warnings: &warnings,
                datalessWarning: "Skipped a timeline file that is not downloaded",
                unreadableWarning: "Skipped an unreadable timeline file"
            ) else { continue }
            filesRead += 1
            parse(text: text, day: day, interval: interval, context: context,
                  warnings: &warnings, evidence: &evidence, seenIDs: &seenIDs)
        }

        evidence.sort { a, b in
            if a.start != b.start { return a.start < b.start }
            if a.end != b.end { return a.end < b.end }
            return a.id < b.id
        }
        let itemWord = source.counts == .planned ? "planned meetings" : "timed entries"
        let note = "\(filesRead) files, \(evidence.count) \(itemWord)"
        return ReaderResult(evidence: evidence, note: note, warnings: warnings,
                            stats: SourceRunStats(filesMatched: matches.count,
                                                  timedEntries: evidence.count,
                                                  skipped: Array(Set(warnings)).sorted()))
    }

    private func parse(text: String, day: NotesSupport.LocalDay, interval: DateInterval, context: ReaderContext,
                       warnings: inout [String], evidence: inout [Evidence], seenIDs: inout Set<String>) {
        let lines = NotesSupport.splitLines(text)
        guard let section = NotesSupport.section(in: lines, headingMatches: {
            NotesSupport.headingMatches($0, pattern: source.heading)
        }) else { return }
        switch source.counts {
        case .attended:
            parseAttended(section, day: day, interval: interval, context: context,
                          warnings: &warnings, evidence: &evidence, seenIDs: &seenIDs)
        case .planned:
            parsePlanned(section, day: day, interval: interval, context: context,
                         warnings: &warnings, evidence: &evidence, seenIDs: &seenIDs)
        }
    }

    private func parseAttended(_ section: [String], day: NotesSupport.LocalDay, interval: DateInterval,
                               context: ReaderContext, warnings: inout [String],
                               evidence: inout [Evidence], seenIDs: inout Set<String>) {
        var blocks: [[String]] = []
        var current: [String]?
        for line in section {
            if line.hasPrefix("- **") || line.hasPrefix("* **") {
                if let current { blocks.append(current) }
                current = [line]
            } else if current != nil {
                current?.append(line)
            }
        }
        if let current { blocks.append(current) }

        for block in blocks {
            let head = block[0]
            guard let match = NotesSupport.timeRangeMatch(in: head) else { continue }
            let title = NotesSupport.title(afterRangeIn: head, upperBound: match.upperBound)
            let joined = block.joined(separator: "\n")
            let fields = NotesSupport.fieldValues(in: joined, fields: source.projectFields)
                .joined(separator: " ")
            let project = context.matcher.project(in: title) ?? context.matcher.project(in: fields)
            let kind: Evidence.Kind = isMeetingTitle(title) ? .journalMeeting : .journalNote
            guard let start = NotesSupport.date(for: day, absoluteMinute: match.range.start, calendar: context.calendar),
                  let end = NotesSupport.date(for: day, absoluteMinute: match.range.end, calendar: context.calendar) else {
                warnings.append("Skipped a timeline entry with an invalid time")
                continue
            }
            guard NotesSupport.overlaps(start, end, interval) else { continue }
            let id = Evidence.id(kind, day.key, head.trimmingCharacters(in: .whitespaces))
            guard seenIDs.insert(id).inserted else { continue }
            evidence.append(Evidence(id: id, kind: kind, start: start, end: end, project: project,
                                     machine: context.machine, localDetail: NotesSupport.truncate(title)))
        }
    }

    private func parsePlanned(_ section: [String], day: NotesSupport.LocalDay, interval: DateInterval,
                              context: ReaderContext, warnings: inout [String],
                              evidence: inout [Evidence], seenIDs: inout Set<String>) {
        let skipWords = source.skipWords.map { $0.lowercased() }.filter { !$0.isEmpty }
        for line in section {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }
            if skipWords.contains(where: { trimmed.lowercased().contains($0) }) { continue }
            guard let match = NotesSupport.timeRangeMatch(in: line, prefixLimit: 60) else { continue }
            // "Title — link — Organizer: … — Attendees: … — Prep: …": names and links must not pick the project.
            let parts = NotesSupport.title(afterRangeIn: line, upperBound: match.upperBound)
                .components(separatedBy: " — ")
            let title = parts[0]
            var fields: [String] = []
            for field in source.projectFields {
                let prefix = field.lowercased() + ":"
                for part in parts.dropFirst() {
                    let trimmedPart = part.trimmingCharacters(in: .whitespaces)
                    if trimmedPart.lowercased().hasPrefix(prefix) {
                        let value = trimmedPart.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
                        if !value.isEmpty { fields.append(value) }
                    }
                }
            }
            let project = context.matcher.project(in: title) ?? context.matcher.project(in: fields.joined(separator: " "))
            guard let start = NotesSupport.date(for: day, absoluteMinute: match.range.start, calendar: context.calendar),
                  let end = NotesSupport.date(for: day, absoluteMinute: match.range.end, calendar: context.calendar) else {
                warnings.append("Skipped a timeline line with an invalid time")
                continue
            }
            guard NotesSupport.overlaps(start, end, interval) else { continue }
            let id = Evidence.id(.plannedMeeting, day.key, trimmed)
            guard seenIDs.insert(id).inserted else { continue }
            evidence.append(Evidence(id: id, kind: .plannedMeeting, start: start, end: end, project: project,
                                     machine: context.machine, localDetail: NotesSupport.truncate(title)))
        }
    }

    private func isMeetingTitle(_ title: String) -> Bool {
        let lower = title.lowercased()
        let noteWords = source.noteWords.map { $0.lowercased() }.filter { !$0.isEmpty }
        let meetingWords = source.meetingWords.map { $0.lowercased() }.filter { !$0.isEmpty }
        guard !noteWords.contains(where: { lower.contains($0) }) else { return false }
        return meetingWords.contains(where: { lower.contains($0) })
    }
}
