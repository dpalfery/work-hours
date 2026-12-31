import FilesReader
import Foundation
import GitReader
import HoursApp
import HoursCore
import HoursEngine
import HoursStore
import MacUsageReader
import NotesReaders
import SessionReaders

let launchArguments = Array(CommandLine.arguments.dropFirst())
if launchArguments.first == "--packaging-exclusive-rename" {
    exit(ExclusiveInstallRename.run(Array(launchArguments.dropFirst())))
}

// Developer tool: runs readers on this Mac and prints summaries. Prints no titles, prompts or note text.
// Usage: hoursctl [--home <folder>] --config <setup file> read <from yyyy-mm-dd> <to yyyy-mm-dd> [reader]
//        hoursctl [--home <folder>] --config <setup file> day <yyyy-mm-dd>
//        hoursctl [--home <folder>] --config <setup file> month <yyyy-mm>
//        hoursctl [--home <folder>] setup check <file>
//        hoursctl [--home <folder>] setup try <file> [days]
//        hoursctl [--home <folder>] setup scan
//        hoursctl [--home <folder>] setup export

func usage() -> Never {
    print("usage: hoursctl [--home <folder>] --config <setup file> read <from yyyy-mm-dd> <to yyyy-mm-dd> [reader]")
    print("       hoursctl [--home <folder>] --config <setup file> day <yyyy-mm-dd>")
    print("       hoursctl [--home <folder>] --config <setup file> month <yyyy-mm>")
    print("       hoursctl [--home <folder>] setup check <file>")
    print("       hoursctl [--home <folder>] setup try <file> [days]")
    print("       hoursctl [--home <folder>] setup scan")
    print("       hoursctl [--home <folder>] setup export")
    exit(2)
}

func makeContext(setup: SetupFile, home: URL) -> ReaderContext {
    let sources = setup.sources ?? SourcesConfig()
    return ReaderContext(home: home,
                         machine: Host.current().localizedName ?? "this Mac",
                         matcher: ProjectMatcher(setup.projects ?? [],
                                                 codeFolders: sources.codeFolderList, home: home),
                         me: setup.me ?? [],
                         sources: sources.perMac)
}

func parseDay(_ text: String, calendar: Calendar) -> DayKey? {
    let parts = text.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count == 3, parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
          parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
    let key = DayKey(text)
    guard let interval = key.interval(calendar: calendar),
          DayKey(interval.start, calendar: calendar) == key else { return nil }
    return key
}

func monthRange(_ text: String, calendar: Calendar) -> (days: [DayKey], interval: DateInterval)? {
    let parts = text.split(separator: "-", omittingEmptySubsequences: false)
    guard parts.count == 2, parts[0].count == 4, parts[1].count == 2,
          parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
          let year = Int(parts[0]), let month = Int(parts[1]), (1...12).contains(month),
          let start = calendar.date(from: DateComponents(year: year, month: month, day: 1)),
          let end = calendar.date(byAdding: .month, value: 1, to: start), end > start else { return nil }
    var days: [DayKey] = []
    var cursor = start
    while cursor < end {
        days.append(DayKey(cursor, calendar: calendar))
        guard let next = calendar.date(byAdding: .day, value: 1, to: cursor), next > cursor else { break }
        cursor = next
    }
    return (days, DateInterval(start: start, end: end))
}

func runRead(_ arguments: [String], context: ReaderContext, setup: SetupFile) {
    guard arguments.count == 4 || arguments.count == 5 else { usage() }
    guard let from = parseDay(arguments[2], calendar: context.calendar)?.interval(calendar: context.calendar)?.start,
          let to = parseDay(arguments[3], calendar: context.calendar)?.interval(calendar: context.calendar)?.end else {
        print("dates must look like 2026-12-22")
        exit(2)
    }
    guard from < to else {
        print("the first date must not be after the last")
        exit(2)
    }
    let readers = DefaultReaders.specs(sources: setup.sources ?? SourcesConfig()).map(\.reader)
    if arguments.count == 5, !readers.contains(where: { $0.name == arguments[4] }) {
        print("unknown reader; use one of: " + readers.map(\.name).joined(separator: ", "))
        exit(2)
    }
    for reader in readers where arguments.count < 5 || reader.name == arguments[4] {
        let began = Date()
        do {
            let result = try reader.read(DateInterval(start: from, end: to), context: context)
            print("\(reader.name): \(result.note) (\(String(format: "%.1f", Date().timeIntervalSince(began))) s)")
            let groups = Dictionary(grouping: result.evidence.filter { $0.app != Evidence.usageRecorded }) { "\($0.kind.rawValue)  \($0.project ?? "-")" }
            for (key, items) in groups.sorted(by: { ($1.value.count, $0.key) < ($0.value.count, $1.key) }).prefix(20) {
                let hours = items.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) } / 3600
                print("  \(items.count)\t\(key)" + (hours > 0 ? String(format: "  %.1f h", hours) : ""))
            }
            let duplicates = result.evidence.count - Set(result.evidence.map(\.id)).count
            if duplicates > 0 { print("  duplicate IDs: \(duplicates)") }
            for warning in Set(result.warnings).sorted().prefix(5) { print("  warning: \(warning)") }
        } catch ReaderError.needsFullDiskAccess {
            print("\(reader.name): needs Full Disk Access")
        } catch ReaderError.notInstalled {
            print("\(reader.name): not installed")
        } catch {
            print("\(reader.name): could not be read (\(type(of: error)))")
        }
    }
}

func withTemporaryStore<T>(_ body: (HoursStore) async throws -> T) async throws -> T {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("hoursctl-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                            attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = try HoursStore(url: directory.appendingPathComponent("hours.sqlite"), machine: "hoursctl")
    return try await body(store)
}

extension String {
    func leftPadded(_ width: Int) -> String { String(repeating: " ", count: max(0, width - count)) + self }
}

func reportWarning(_ text: String) {
    FileHandle.standardError.write(Data(("warning: " + text + "\n").utf8))
}

func runReport(days: [DayKey], interval: DateInterval, context: ReaderContext,
               setup: SetupFile) async {
    do {
        try await withTemporaryStore { store in
            try await store.importSetup(setup)
            var allEvidence: [Evidence] = []
            for spec in DefaultReaders.specs(sources: setup.sources ?? SourcesConfig()) {
                do {
                    let result = try spec.reader.read(interval, context: context)
                    allEvidence.append(contentsOf: result.evidence)
                    for warning in result.warnings.prefix(5) {
                        reportWarning("\(spec.name): \(warning)")
                    }
                } catch let error as ReaderError {
                    switch error {
                    case .notInstalled:
                        continue
                    case .needsFullDiskAccess:
                        reportWarning("\(spec.name): needs Full Disk Access")
                    }
                } catch {
                    reportWarning("\(spec.name): could not be read")
                }
            }
            try await store.replaceEvidence(allEvidence, kinds: Set(Evidence.Kind.allCases), in: interval)
            let codes = try await store.codes()
            let rules = try await store.rules()
            let workday = try await store.workday()
            let evidence = try await store.evidence(in: interval)
            let engine = Engine(calendar: context.calendar, workday: workday.window)
            var results: [DayKey: DayResult] = [:]
            for day in days {
                guard let dayInterval = day.interval(calendar: context.calendar) else { continue }
                let dayEvidence = evidence.filter { item in
                    item.kind == .appFocus
                        ? item.start.addingTimeInterval(-600) < dayInterval.end && item.end.addingTimeInterval(600) > dayInterval.start
                        : item.start < dayInterval.end && item.end > dayInterval.start
                }
                results[day] = engine.result(for: day, evidence: dayEvidence, rules: rules,
                                             codes: codes, corrections: [])
            }
            printReport(days: days, results: results, codes: codes)
        }
    } catch {
        print("could not open a temporary store")
        exit(1)
    }
}

func printReport(days: [DayKey], results: [DayKey: DayResult], codes: [TimeCode]) {
    var assigned: [String: [String: [Confidence: TimeInterval]]] = [:]
    var reviewTotal: TimeInterval = 0
    var ignoredTotal: TimeInterval = 0
    for day in days {
        guard let result = results[day] else { continue }
        for allocation in result.allocations {
            switch allocation.status {
            case .assigned:
                guard let code = allocation.code else { continue }
                let project = allocation.project ?? "(no project)"
                assigned[code, default: [:]][project, default: [:]][allocation.confidence, default: 0] += allocation.duration
            case .review:
                reviewTotal += allocation.duration
            case .ignored:
                ignoredTotal += allocation.duration
            }
        }
    }
    let knownCodes = Set(codes.map(\.code))
    let codeOrder = codes.map(\.code) + assigned.keys.filter { !knownCodes.contains($0) }.sorted()
    var printedAny = false
    for code in codeOrder {
        guard let projects = assigned[code], !projects.isEmpty else { continue }
        printedAny = true
        let codeTotal = projects.values.reduce(0) { $0 + $1.values.reduce(0, +) }
        print("\(code)  \(HoursText.hours(codeTotal))")
        for project in projects.keys.sorted() {
            let byConfidence = projects[project] ?? [:]
            let projectTotal = byConfidence.values.reduce(0, +)
            let parts = [Confidence.high, .medium, .low].compactMap { confidence -> String? in
                let seconds = byConfidence[confidence] ?? 0
                return seconds > 0 ? "\(confidence.rawValue) \(HoursText.hours(seconds))" : nil
            }
            print("  \(project)  \(HoursText.hours(projectTotal))" + (parts.isEmpty ? "" : " (" + parts.joined(separator: ", ") + ")"))
        }
    }
    if days.count > 1 {
        print("day          booked  review  not counted")
        for day in days {
            func total(_ status: Allocation.Status) -> String {
                let seconds = results[day]?.allocations.filter { $0.status == status }.reduce(0) { $0 + $1.duration } ?? 0
                return HoursText.hoursValue(seconds).leftPadded(6)
            }
            print("\(day.description)  \(total(.assigned))  \(total(.review))  \(total(.ignored))")
        }
    }
    if !printedAny {
        print("No assigned hours.")
    }
    func breakdown(_ status: Allocation.Status) {
        var hours: [String: [Confidence: TimeInterval]] = [:]
        for allocation in days.compactMap({ results[$0] }).flatMap(\.allocations) where allocation.status == status {
            hours[allocation.project ?? "(no project)", default: [:]][allocation.confidence, default: 0] += allocation.duration
        }
        for (project, split) in hours.sorted(by: { $0.value.values.reduce(0, +) > $1.value.values.reduce(0, +) }) {
            print("  \(project)  " + [Confidence.high, .medium, .low].compactMap { level in
                split[level].map { "\(level.rawValue) \(HoursText.hours($0))" } }.joined(separator: ", "))
        }
    }
    if reviewTotal > 0 {
        print("Needs review  \(HoursText.hours(reviewTotal))")
        breakdown(.review)
    }
    if ignoredTotal > 0 {
        print("Not counted  \(HoursText.hours(ignoredTotal))")
        breakdown(.ignored)
    }
}

func runSetup(_ arguments: [String], home: URL, explicitHome: Bool) async -> Never {
    guard arguments.count >= 2 else { usage() }
    switch arguments[1] {
    case "check":
        guard arguments.count == 3 else { usage() }
        let result = SetupCommandLogic.check(file: URL(fileURLWithPath: arguments[2]), home: home)
        print(result.text)
        exit(result.exitCode)
    case "try":
        guard arguments.count == 3 || arguments.count == 4 else { usage() }
        var days: Int?
        if arguments.count == 4 {
            guard let value = Int(arguments[3]), value > 0 else {
                print("days must be a positive number")
                exit(2)
            }
            days = value
        }
        let result = SetupCommandLogic.tryRun(
            file: URL(fileURLWithPath: arguments[2]), days: days, home: home,
            now: Date(), timeZone: .current,
            machine: Host.current().localizedName ?? "hoursctl"
        )
        print(result.text)
        exit(result.exitCode)
    case "scan":
        guard arguments.count == 2 else { usage() }
        let result = SetupCommandLogic.scan(home: home)
        print(result.text)
        exit(result.exitCode)
    case "export":
        guard arguments.count == 2 else { usage() }
        let me: [String]?
        if explicitHome {
            me = nil
        } else {
            me = UserDefaults(suiteName: "com.dpalfery.workhours")?.stringArray(forKey: AppSettings.meKey)
        }
        let result = await SetupCommandLogic.export(home: home, me: me)
        print(result.text)
        exit(result.exitCode)
    default:
        usage()
    }
}

LaunchPolicy.disableDatalessReads()
var arguments = launchArguments
var explicitHome: URL?
if let index = arguments.firstIndex(of: "--home") {
    guard index + 1 < arguments.count else {
        print("missing path after --home")
        exit(2)
    }
    explicitHome = URL(fileURLWithPath: arguments[index + 1])
    arguments.removeSubrange(index...(index + 1))
} else if let index = arguments.firstIndex(where: { $0.hasPrefix("--home=") }) {
    explicitHome = URL(fileURLWithPath: String(arguments[index].dropFirst("--home=".count)))
    arguments.remove(at: index)
}
let home = explicitHome ?? FileManager.default.homeDirectoryForCurrentUser

if arguments.first == "setup" {
    await runSetup(arguments, home: home, explicitHome: explicitHome != nil)
}

guard !arguments.isEmpty else {
    print("missing --config <setup file>")
    usage()
}
var configPath: String?
if let index = arguments.firstIndex(of: "--config") {
    guard index + 1 < arguments.count else {
        print("missing path after --config")
        exit(2)
    }
    configPath = arguments[index + 1]
    arguments.removeSubrange(index...(index + 1))
} else if let index = arguments.firstIndex(where: { $0.hasPrefix("--config=") }) {
    configPath = String(arguments[index].dropFirst("--config=".count))
    arguments.remove(at: index)
}
guard let configPath else {
    print("missing --config <setup file>")
    usage()
}
let setup: SetupFile
do {
    setup = try SetupFile.decode(from: URL(fileURLWithPath: configPath))
} catch {
    print((error as? LocalizedError)?.errorDescription ?? "could not read the setup file")
    exit(2)
}
let setupProblems = SetupValidation.problems(in: setup)
guard setupProblems.isEmpty else {
    for problem in setupProblems { print(problem) }
    exit(2)
}
let context = makeContext(setup: setup, home: home)

switch arguments[0] {
case "read":
    runRead(arguments, context: context, setup: setup)
case "day":
    guard arguments.count == 2, let key = parseDay(arguments[1], calendar: context.calendar),
          let interval = key.interval(calendar: context.calendar) else {
        print("day must look like 2026-12-22")
        exit(2)
    }
    print("Day \(key.description)")
    await runReport(days: [key], interval: interval, context: context, setup: setup)
case "month":
    guard arguments.count == 2, let range = monthRange(arguments[1], calendar: context.calendar) else {
        print("month must look like 2026-12")
        exit(2)
    }
    print("Month \(arguments[1])")
    await runReport(days: range.days, interval: range.interval, context: context, setup: setup)
default:
    usage()
}
