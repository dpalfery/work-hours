import Darwin
import Foundation
import HoursCore
import HoursEngine
import HoursStore

public struct SetupCommandResult: Equatable, Sendable {
    public var lines: [String]
    public var exitCode: Int32

    public init(lines: [String] = [], exitCode: Int32 = 0) {
        self.lines = lines
        self.exitCode = exitCode
    }

    public var text: String {
        lines.joined(separator: "\n")
    }
}

/// Logic behind `hoursctl setup check | try | scan | export`, kept here so tests can reach it.
public enum SetupCommandLogic {
    public static func check(file: URL, home: URL) -> SetupCommandResult {
        let setup: SetupFile
        do {
            setup = try SetupFile.decode(from: file)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? "could not read the setup file"
            return SetupCommandResult(lines: [message], exitCode: 2)
        }
        let problems = SetupValidation.problems(in: setup)
        let warnings = SetupValidation.warnings(in: setup, home: home)
        var lines = problems
        lines.append(contentsOf: warnings.map { "warning: " + $0 })
        if problems.isEmpty && warnings.isEmpty {
            lines.append("No problems.")
        }
        return SetupCommandResult(lines: lines, exitCode: problems.isEmpty ? 0 : 2)
    }

    public static func tryRun(file: URL, days: Int? = nil, home: URL,
                              now: Date = Date(), timeZone: TimeZone = .current,
                              machine: String = "hoursctl") -> SetupCommandResult {
        let setup: SetupFile
        do {
            setup = try SetupFile.decode(from: file)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? "could not read the setup file"
            return SetupCommandResult(lines: [message], exitCode: 2)
        }
        let problems = SetupValidation.problems(in: setup)
        guard problems.isEmpty else {
            return SetupCommandResult(lines: problems, exitCode: 2)
        }
        let count = days ?? 7
        guard count > 0 else {
            return SetupCommandResult(lines: ["days must be a positive number"], exitCode: 2)
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let startOfToday = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -(count - 1), to: startOfToday) ?? startOfToday
        let end = max(now, start.addingTimeInterval(1))
        let interval = DateInterval(start: start, end: end)
        let sources = setup.sources ?? SourcesConfig()
        let context = ReaderContext(
            home: home, machine: machine,
            matcher: ProjectMatcher(setup.projects ?? [], codeFolders: sources.codeFolderList, home: home),
            me: setup.me ?? [], timeZone: timeZone, sources: sources.perMac
        )
        let specs = DefaultReaders.specs(sources: sources)
        var lines: [String] = []
        var evidence: [Evidence] = []
        for spec in specs {
            do {
                let result = try spec.reader.read(interval, context: context)
                lines.append("\(spec.name): \(result.note)")
                evidence.append(contentsOf: result.evidence)
                let warnings = Array(Set(result.warnings)).sorted()
                for warning in warnings.prefix(5) {
                    lines.append("  warning: \(warning)")
                }
            } catch let error as ReaderError {
                switch error {
                case .notInstalled: lines.append("\(spec.name): not installed")
                case .needsFullDiskAccess: lines.append("\(spec.name): needs Full Disk Access")
                }
            } catch {
                lines.append("\(spec.name): could not be read")
            }
        }

        let calendarDays = daysIn(start...end, calendar: calendar)
        let engine = Engine(calendar: calendar, workday: sources.workdayValue.window)
        let rules = setup.rules ?? []
        let codes = setup.codes ?? []
        var results: [DayKey: DayResult] = [:]
        for day in calendarDays {
            results[day] = engine.result(for: day, evidence: evidence, rules: rules,
                                         codes: codes, corrections: [])
        }

        lines.append(contentsOf: hoursLines(results: results, days: calendarDays, codes: codes))

        let knownProjects = Set((setup.projects ?? []).map(\.name))
        let unmatched = Set(evidence.compactMap(\.project).filter { !$0.isEmpty && !knownProjects.contains($0) }).sorted()
        let noProject = evidence.filter { ($0.project ?? "").isEmpty }.count
        if !unmatched.isEmpty || noProject > 0 {
            lines.append("Folders or repositories that match no project")
            for name in unmatched { lines.append("  \(name)") }
            if noProject > 0 { lines.append("  \(noProject) items with no project") }
        } else {
            lines.append("Folders or repositories that match no project: none")
        }
        return SetupCommandResult(lines: lines, exitCode: 0)
    }

    private static func daysIn(_ range: ClosedRange<Date>, calendar: Calendar) -> [DayKey] {
        var days: [DayKey] = []
        var cursor = calendar.startOfDay(for: range.lowerBound)
        let last = calendar.startOfDay(for: range.upperBound)
        var guardCount = 0
        while cursor <= last, guardCount < 400 {
            days.append(DayKey(cursor, calendar: calendar))
            guard let next = calendar.date(byAdding: .day, value: 1, to: cursor), next > cursor else { break }
            cursor = next
            guardCount += 1
        }
        return days
    }

    private static func hoursLines(results: [DayKey: DayResult], days: [DayKey],
                                   codes: [TimeCode]) -> [String] {
        var assigned: [String: [String: TimeInterval]] = [:]
        var review: TimeInterval = 0
        var ignored: TimeInterval = 0
        for day in days {
            guard let result = results[day] else { continue }
            for allocation in result.allocations {
                switch allocation.status {
                case .assigned:
                    guard let code = allocation.code else { continue }
                    assigned[code, default: [:]][allocation.project ?? "(no project)", default: 0] += allocation.duration
                case .review:
                    review += allocation.duration
                case .ignored:
                    ignored += allocation.duration
                }
            }
        }
        var lines = ["Hours by code and project"]
        let known = Set(codes.map(\.code))
        let order = codes.map(\.code) + assigned.keys.filter { !known.contains($0) }.sorted()
        var printed = false
        for code in order {
            guard let projects = assigned[code], !projects.isEmpty else { continue }
            printed = true
            let total = projects.values.reduce(0, +)
            lines.append("\(code)  \(hoursText(total))")
            for project in projects.keys.sorted() {
                lines.append("  \(project)  \(hoursText(projects[project] ?? 0))")
            }
        }
        if !printed { lines.append("No assigned hours.") }
        if review > 0 { lines.append("Needs review  \(hoursText(review))") }
        if ignored > 0 { lines.append("Not counted  \(hoursText(ignored))") }
        return lines
    }

    private static func hoursText(_ seconds: TimeInterval) -> String {
        String(format: "%.1f h", locale: Locale(identifier: "en_US_POSIX"), max(0, seconds) / 3600)
    }

    // MARK: - Scan

    public static func scan(home: URL) -> SetupCommandResult {
        var lines: [String] = []
        let fileManager = FileManager.default

        let codeNames: Set<String> = ["git", "code", "developer", "projects", "src"]
        let homeNames = (try? fileManager.contentsOfDirectory(atPath: home.path))?.sorted() ?? []
        for name in homeNames where codeNames.contains(name.lowercased()) {
            let folder = home.appending(path: name)
            guard isRealDirectory(folder) else { continue }
            let repos = repositoryCount(in: folder)
            lines.append("Code folder: \(name) (\(repos) repositories)")
        }

        let syncRoot = home.appending(path: "Library/CloudStorage")
        let syncFolders = PathPattern("~/Library/CloudStorage/OneDrive*").matchDirectories(in: home)
        var syncPaths = Set(syncFolders.map(\.url.standardizedFileURL.path))
        let extraSync = [
            home.appending(path: "Library/Mobile Documents"),
            home.appending(path: "Dropbox"),
            home.appending(path: "Google Drive"),
            home.appending(path: "Box"),
        ]
        for folder in extraSync where isDirectory(folder) {
            syncPaths.insert(folder.standardizedFileURL.path)
        }
        for path in syncPaths.sorted() {
            let url = URL(fileURLWithPath: path)
            let children = (try? fileManager.contentsOfDirectory(atPath: path))?.filter {
                !$0.hasPrefix(".") && isDirectory(url.appending(path: $0))
            } ?? []
            let display = displayPath(url, home: home)
            lines.append("Sync folder: \(display) (\(children.count) folders)")
        }
        if isDirectory(syncRoot) {
            let all = (try? fileManager.contentsOfDirectory(atPath: syncRoot.path))?
                .filter { !$0.hasPrefix(".") } ?? []
            for name in all where !name.hasPrefix("OneDrive") {
                let folder = syncRoot.appending(path: name)
                guard isDirectory(folder) else { continue }
                let display = displayPath(folder, home: home)
                lines.append("Sync folder: \(display) (not OneDrive)")
            }
        }

        let notesRoots = topLevelRoots(home: home)
        var visited = 0
        var seenPath = Set<String>()
        for root in notesRoots {
            scanNotes(root: root, home: home, depth: 0, visited: &visited, seen: &seenPath, lines: &lines)
        }
        if lines.isEmpty { lines.append("No likely sources found.") }
        return SetupCommandResult(lines: lines, exitCode: 0)
    }

    private static func topLevelRoots(home: URL) -> [URL] {
        var roots: [URL] = []
        let names = (try? FileManager.default.contentsOfDirectory(atPath: home.path))?.sorted() ?? []
        let skip: Set<String> = ["Library", ".Trash", ".git", ".cache", "node_modules", "Applications"]
        for name in names where !name.hasPrefix(".") && !skip.contains(name) {
            let url = home.appending(path: name)
            if isRealDirectory(url) { roots.append(url) }
        }
        let cloud = home.appending(path: "Library/CloudStorage")
        if isDirectory(cloud) {
            let folders = (try? FileManager.default.contentsOfDirectory(atPath: cloud.path))?.sorted() ?? []
            for name in folders where !name.hasPrefix(".") {
                let url = cloud.appending(path: name)
                if isRealDirectory(url) { roots.append(url) }
            }
        }
        return roots
    }

    private static let dateNameRegex = try? NSRegularExpression(pattern: #"\d{4}-\d{2}-\d{2}"#)
    private static let noteTypes: Set<String> = ["md", "markdown", "txt"]
    private static let scanSkip: Set<String> = [
        "node_modules", ".git", ".obsidian", ".build", "DerivedData", "Caches", ".cache",
    ]

    private static func scanNotes(root: URL, home: URL, depth: Int, visited: inout Int,
                                  seen: inout Set<String>, lines: inout [String]) {
        guard depth <= 4, visited < 5000 else { return }
        visited += 1
        let path = root.standardizedFileURL.path
        guard seen.insert(path).inserted else { return }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else { return }
        // A repository holds code, and its dated files are not anyone's daily notes.
        guard !names.contains(".git") else { return }
        var datedFiles = 0
        var childFolders: [String] = []
        for name in names.sorted() where !name.hasPrefix(".") {
            let child = root.appending(path: name)
            var info = stat()
            guard lstat(child.path, &info) == 0 else { continue }
            let type = info.st_mode & S_IFMT
            if type == S_IFLNK { continue }
            if type == S_IFDIR {
                if !scanSkip.contains(name) { childFolders.append(name) }
            } else if type == S_IFREG, noteTypes.contains(child.pathExtension.lowercased()),
                      let regex = dateNameRegex {
                let range = NSRange(name.startIndex..., in: name)
                if regex.firstMatch(in: name, options: [], range: range) != nil {
                    datedFiles += 1
                }
            }
        }
        if datedFiles > 0 {
            lines.append("Notes folder: \(displayPath(root, home: home)) (\(datedFiles) dated files)")
        }
        for name in childFolders {
            scanNotes(root: root.appending(path: name), home: home, depth: depth + 1,
                      visited: &visited, seen: &seen, lines: &lines)
        }
    }

    private static func repositoryCount(in folder: URL) -> Int {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var count = 0
        for name in names where !name.hasPrefix(".") {
            let child = folder.appending(path: name)
            guard isDirectory(child) else { continue }
            if FileManager.default.fileExists(atPath: child.appending(path: ".git").path) {
                count += 1
            } else {
                let nested = (try? FileManager.default.contentsOfDirectory(atPath: child.path)) ?? []
                for sub in nested where !sub.hasPrefix(".") {
                    let subfolder = child.appending(path: sub)
                    if isDirectory(subfolder),
                       FileManager.default.fileExists(atPath: subfolder.appending(path: ".git").path) {
                        count += 1
                    }
                }
            }
        }
        return count
    }

    /// Links are left out, because sources do not follow them.
    private static func isRealDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    private static func displayPath(_ url: URL, home: URL) -> String {
        let homePath = home.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        if path == homePath { return "~" }
        if path.hasPrefix(homePath + "/") { return "~/" + path.dropFirst(homePath.count + 1) }
        return path
    }

    // MARK: - Export

    public static func export(home: URL, me: [String]? = nil) async -> SetupCommandResult {
        let url = AppPaths.storeURL(home: home)
        do {
            let store = try HoursStore(readOnlyURL: url)
            let projects = try await store.projects()
            let codes = try await store.codes()
            let rules = try await store.rules()
            let workday = try await store.workday()
            let perMac = try await store.sourcesConfig()
            let sources = SourcesConfig(
                off: perMac.offList, codeFolders: perMac.codeFolderList, workday: workday,
                transcripts: perMac.transcriptList, timelines: perMac.timelineList,
                documents: perMac.documentList
            )
            let setup = SetupFile(version: SetupFile.currentVersion, me: me,
                                  projects: projects, codes: codes, rules: rules, sources: sources)
            let data = try setup.encode()
            guard let text = String(data: data, encoding: .utf8) else {
                return SetupCommandResult(lines: ["Could not write the setup"], exitCode: 1)
            }
            return SetupCommandResult(lines: text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init),
                                      exitCode: 0)
        } catch {
            let message = (error as? LocalizedError)?.errorDescription ?? "Could not open the hours store"
            return SetupCommandResult(lines: [message], exitCode: 1)
        }
    }
}
