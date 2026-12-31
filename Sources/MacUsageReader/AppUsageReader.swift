import AppUsage
import Foundation
import HoursCore

public struct AppUsageReader: EvidenceReader {
    public var name: String { "Mac usage" }

    /// App focus spells shorter apart than this join into one visit.
    private static let mergeGap: TimeInterval = 60

    /// The window and count that make a cluster of app switches trustworthy in a dark stretch.
    private static let switchWindow: TimeInterval = 600
    private static let switchMinimum = 3

    /// How far beyond the interval to look for display records; longer than macOS keeps them.
    private static let displayHistory: TimeInterval = 60 * 86_400

    /// The lock screen and screen saver are not apps the user was working in.
    private static let ignoredBundleIDs: Set<String> = [
        "com.apple.loginwindow",
        "com.apple.ScreenSaver.Engine",
    ]

    public init() {}

    public func read(_ interval: DateInterval, context: ReaderContext) throws -> ReaderResult {
        guard interval.duration > 0 else {
            return ReaderResult(evidence: [], note: "no app usage")
        }
        let store = UsageStore(locations: UsageLocations(home: context.home))
        var warnings: [String] = []

        // The store's full history bounds the coverage markers and caps an unclosed spell.
        var ranges: [String: (earliest: Date, latest: Date)] = [:]
        do {
            for info in try store.sources() {
                if let earliest = info.earliest, let latest = info.latest {
                    ranges[info.id] = (earliest, latest)
                }
            }
        } catch {
            // The reads below report a refusal; coverage is simply unknown here.
        }

        var biomeFragments: [UsageFragment] = []
        let biomeNow = min(interval.end, ranges["biome.screentime"]?.latest ?? interval.end)
        do {
            biomeFragments = try store.fragments(in: interval, source: .biome, now: biomeNow)
        } catch {
            switch error {
            case .needsFullDiskAccess(let path):
                throw ReaderError.needsFullDiskAccess(path)
            case .noUsageData:
                break
            case .unreadable:
                warnings.append("Biome app usage could not be read")
            }
        }

        var fragments = biomeFragments
        var fallbackDays = 0
        var knowledgeUnavailable = false
        for day in Self.days(in: interval, calendar: context.calendar) {
            let coveredByBiome = biomeFragments.contains { $0.start < day.end && $0.end > day.start }
            if coveredByBiome || knowledgeUnavailable { continue }
            do {
                let fallback = try store.fragments(in: day, source: .knowledge, now: day.end)
                if !fallback.isEmpty {
                    fragments.append(contentsOf: fallback)
                    fallbackDays += 1
                }
            } catch {
                switch error {
                case .needsFullDiskAccess(let path):
                    throw ReaderError.needsFullDiskAccess(path)
                case .noUsageData:
                    knowledgeUnavailable = true
                case .unreadable:
                    knowledgeUnavailable = true
                    let warning = "knowledgeC app usage could not be read"
                    if !warnings.contains(warning) { warnings.append(warning) }
                }
            }
        }

        let kept = fragments.filter {
            !Self.ignoredBundleIDs.contains($0.bundleID) && $0.end > $0.start
        }

        // A dark stretch is a gap between two recorded lit sessions; before the first
        // and after the last is unknown, not dark. Looks past both ends of the interval, because
        // a day that was dark throughout has no lit session of its own.
        let around = DateInterval(start: interval.start - Self.displayHistory, end: interval.end + Self.displayHistory)
        var lit: [DateInterval] = []
        do {
            lit = Self.merged(try store.screenSessions(in: around).map {
                DateInterval(start: $0.start, end: $0.end)
            }.filter { $0.duration > 0 })
        } catch {
            warnings.append("App focus kept: display records could not be read")
        }
        if lit.isEmpty && !warnings.contains(where: { $0.localizedCaseInsensitiveContains("display records") }) {
            warnings.append("App focus kept: display records missing")
        }

        let allowed: [DateInterval]
        if lit.isEmpty {
            allowed = [interval]
        } else {
            allowed = Self.allowedIntervals(lit: lit, interval: interval,
                                            switches: Self.switchTimes(in: kept))
        }

        // The library joins fragments with time away <= mergeGap; the brief asks for less than 60 s.
        let visits = UsageSummaries.visits(kept, mergeGap: Self.mergeGap.nextDown)
        var focusEvidence: [Evidence] = []
        for visit in visits {
            for window in allowed {
                let start = max(visit.start, window.start, interval.start)
                let end = min(visit.end, window.end, interval.end)
                guard end > start else { continue }
                for piece in DaySplitting.split(start: start, end: end, calendar: context.calendar) {
                    let pieceStart = max(piece.start, interval.start)
                    let pieceEnd = min(piece.end, interval.end)
                    guard pieceEnd > pieceStart else { continue }
                    let id = Evidence.id(.appFocus, context.machine, visit.bundleID, evidenceTimeKey(pieceStart))
                    focusEvidence.append(Evidence(id: id, kind: .appFocus, start: pieceStart, end: pieceEnd,
                                                  project: nil, machine: context.machine, app: visit.bundleID))
                }
            }
        }

        let markers = Self.usageRecordedMarkers(in: interval, ranges: ranges,
                                                fallbackUsed: fallbackDays > 0, fragments: fragments,
                                                context: context)
        var evidence = focusEvidence + markers
        evidence.sort { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            let leftApp = lhs.app ?? ""
            let rightApp = rhs.app ?? ""
            if leftApp != rightApp { return leftApp < rightApp }
            return lhs.id < rhs.id
        }

        let dayCount = Set(focusEvidence.map { DayKey($0.start, calendar: context.calendar) }).count
        let note: String
        if focusEvidence.isEmpty && markers.isEmpty {
            note = "no app usage"
        } else if fallbackDays > 0 {
            let days = fallbackDays == 1 ? "day" : "days"
            let source = biomeFragments.isEmpty
                ? "knowledgeC fallback for \(fallbackDays) \(days)"
                : "Biome with knowledgeC fallback for \(fallbackDays) \(days)"
            note = "\(focusEvidence.count) app periods, \(dayCount) days from \(source)"
        } else {
            note = "\(focusEvidence.count) app periods, \(dayCount) days from Biome"
        }
        return ReaderResult(evidence: evidence, note: note, warnings: warnings)
    }

    /// The pieces of the interval, one per calendar day, clipped to the interval.
    private static func days(in interval: DateInterval, calendar: Calendar) -> [DateInterval] {
        var result: [DateInterval] = []
        var cursor = interval.start
        while cursor < interval.end {
            let dayStart = calendar.startOfDay(for: cursor)
            guard let next = calendar.date(byAdding: .day, value: 1, to: dayStart), next > cursor else { break }
            let start = max(dayStart, interval.start)
            let end = min(next, interval.end)
            if end > start { result.append(DateInterval(start: start, end: end)) }
            cursor = next
        }
        return result
    }

    /// The times the app in front changed, from start-ordered focus spells.
    private static func switchTimes(in fragments: [UsageFragment]) -> [Date] {
        let ordered = fragments.sorted { lhs, rhs in
            if lhs.start != rhs.start { return lhs.start < rhs.start }
            return lhs.bundleID < rhs.bundleID
        }
        var times: [Date] = []
        var previous: String?
        for fragment in ordered {
            if let previous, previous != fragment.bundleID {
                times.append(fragment.start)
            }
            previous = fragment.bundleID
        }
        return times
    }

    /// Lit sessions, unknown stretches at the ends, and dense-switch windows inside dark stretches.
    private static func allowedIntervals(lit: [DateInterval], interval: DateInterval,
                                         switches: [Date]) -> [DateInterval] {
        var allowed = lit
        if let first = lit.first, first.start > interval.start {
            allowed.append(DateInterval(start: interval.start, end: first.start))
        }
        if let last = lit.last, last.end < interval.end {
            allowed.append(DateInterval(start: last.end, end: interval.end))
        }
        for index in 0..<max(0, lit.count - 1) {
            let gapStart = lit[index].end
            let gapEnd = lit[index + 1].start
            guard gapEnd > gapStart else { continue }
            allowed.append(contentsOf: exceptionWindows(in: DateInterval(start: gapStart, end: gapEnd),
                                                        switches: switches))
        }
        return merged(allowed)
    }

    /// Windows inside a dark stretch where at least three switches fall within ten minutes.
    private static func exceptionWindows(in dark: DateInterval, switches: [Date]) -> [DateInterval] {
        let inside = switches.filter { $0 >= dark.start && $0 <= dark.end }
        guard inside.count >= switchMinimum else { return [] }
        var windows: [DateInterval] = []
        for index in 0..<(inside.count - switchMinimum + 1) {
            var last = index + switchMinimum - 1
            while last + 1 < inside.count,
                  inside[last + 1].timeIntervalSince(inside[index]) <= switchWindow {
                last += 1
            }
            if inside[last].timeIntervalSince(inside[index]) <= switchWindow,
               inside[last] > inside[index] {
                windows.append(DateInterval(start: inside[index], end: inside[last]))
            }
        }
        return merged(windows)
    }

    private static func merged(_ intervals: [DateInterval]) -> [DateInterval] {
        let sorted = intervals.filter { $0.duration > 0 }.sorted {
            $0.start != $1.start ? $0.start < $1.start : $0.end < $1.end
        }
        var result: [DateInterval] = []
        for item in sorted {
            if let last = result.last, item.start <= last.end {
                if item.end > last.end {
                    result[result.count - 1] = DateInterval(start: last.start, end: item.end)
                }
            } else {
                result.append(item)
            }
        }
        return result
    }

    /// One marker for each day in the interval inside the app usage store's recorded range.
    private static func usageRecordedMarkers(in interval: DateInterval,
                                             ranges: [String: (earliest: Date, latest: Date)],
                                             fallbackUsed: Bool, fragments: [UsageFragment],
                                             context: ReaderContext) -> [Evidence] {
        var bought: [(start: Date, end: Date)] = []
        if let biome = ranges["biome.screentime"] { bought.append((biome.earliest, biome.latest)) }
        if fallbackUsed || ranges["biome.screentime"] == nil,
           let knowledge = ranges["knowledge.app-usage"] {
            bought.append((knowledge.earliest, knowledge.latest))
        }
        if bought.isEmpty, let first = fragments.map(\.start).min(), let last = fragments.map(\.end).max() {
            bought.append((first, last))
        }
        guard let rangeStart = bought.map(\.start).min(), let rangeEnd = bought.map(\.end).max() else {
            return []
        }
        let firstDay = DayKey(rangeStart, calendar: context.calendar)
        let lastDay = DayKey(rangeEnd, calendar: context.calendar)
        var markers: [Evidence] = []
        var cursor = context.calendar.startOfDay(for: interval.start)
        while cursor < interval.end {
            guard let next = context.calendar.date(byAdding: .day, value: 1, to: cursor),
                  next > cursor else { break }
            let day = DayKey(cursor, calendar: context.calendar)
            if day >= firstDay && day <= lastDay {
                let end = min(next, interval.end)
                if end > cursor {
                    let id = Evidence.id(.appFocus, context.machine, Evidence.usageRecorded, day.description)
                    markers.append(Evidence(id: id, kind: .appFocus, start: cursor, end: end, project: nil,
                                            machine: context.machine, app: Evidence.usageRecorded))
                }
            }
            cursor = next
        }
        return markers
    }
}
