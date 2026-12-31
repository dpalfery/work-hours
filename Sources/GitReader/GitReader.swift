import Darwin
import Foundation
import HoursCore

/// Reads commits and reflog actions from git repositories under `context.home`.
public struct GitReader: EvidenceReader {
    public let name = "git"
    private let gitProcess: GitProcess

    public init() {
        gitProcess = GitProcess()
    }

    public func read(_ interval: DateInterval, context: ReaderContext) throws -> ReaderResult {
        let folders = RepoLocator.find(in: context.home)
        var seenCommon = Set<String>()
        var evidence: [String: Evidence] = [:]
        var warnings: [String] = []
        if context.me.isEmpty {
            warnings.append("Add your name in Settings so your commits count")
        }
        var repoCount = 0

        for folder in folders {
            let label = RepoLocator.label(for: folder, home: context.home)

            let commonResult: GitResult
            do {
                commonResult = try gitProcess.run(["rev-parse", "--path-format=absolute", "--git-common-dir"],
                                                   in: folder)
            } catch {
                warnings.append("git: could not run git in \(label)")
                continue
            }
            if commonResult.timedOut {
                warnings.append("git: timed out reading \(label)")
                continue
            }
            guard commonResult.status == 0 else {
                warnings.append("git: skipped \(label): not a readable repository")
                continue
            }
            let commonRaw = commonResult.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !commonRaw.isEmpty else {
                warnings.append("git: skipped \(label): no git directory")
                continue
            }
            let common = URL(fileURLWithPath: commonRaw).standardizedFileURL.resolvingSymlinksInPath().path
            if RepoLocator.isToolManaged(common) { continue }
            guard seenCommon.insert(common).inserted else { continue }
            repoCount += 1

            let remoteResult: GitResult
            do {
                remoteResult = try gitProcess.run(["remote", "get-url", "origin"], in: folder)
            } catch {
                warnings.append("git: could not run git in \(label)")
                continue
            }
            if remoteResult.timedOut {
                warnings.append("git: timed out reading \(label)")
                continue
            }
            let remote = remoteResult.status == 0 ? Self.sanitizeRemote(remoteResult.text) : ""
            let relative = RepoLocator.relativePath(folder, from: context.home)
            let project = Self.project(remote: remote, relativeFolder: relative, folder: folder,
                                       matcher: context.matcher)

            var skippedLines = 0
            var madeHere = Self.commitsMadeInWorktrees(of: common)
            let reflogResult: GitResult
            do {
                reflogResult = try gitProcess.run(["reflog", "--all", "-z", "--date=unix",
                                                   "--format=%gd%x1f%H%x1f%gs"], in: folder)
            } catch {
                warnings.append("git: could not run git in \(label)")
                continue
            }
            if reflogResult.timedOut {
                warnings.append("git: timed out reading \(label)")
                continue
            }
            if reflogResult.status != 0 {
                warnings.append("git: could not read reflog in \(label)")
            } else {
                for record in reflogResult.text.split(separator: "\0", omittingEmptySubsequences: true) {
                    let parts = record.split(separator: "\u{1f}", maxSplits: 2, omittingEmptySubsequences: false)
                    guard parts.count == 3, let timestamp = Self.selectorTimestamp(String(parts[0])) else {
                        skippedLines += 1
                        continue
                    }
                    let subject = String(parts[2])
                    if Self.createsCommit(subject) { madeHere.insert(String(parts[1])) }
                    guard Self.isGitAction(subject) else { continue }
                    let date = Date(timeIntervalSince1970: timestamp)
                    guard interval.contains(date) else { continue }
                    let bucket = Int((timestamp / 60).rounded(.down) * 60)
                    let id = Evidence.id(.gitAction, project, String(bucket), context.machine)
                    if evidence[id] == nil {
                        evidence[id] = Evidence(id: id, kind: .gitAction,
                                                start: Date(timeIntervalSince1970: TimeInterval(bucket)),
                                                project: project, machine: context.machine)
                    }
                }
            }

            let logResult: GitResult
            do {
                // `--since` tests the commit date, which is never earlier than the author date used below
                // except by clock skew; a day of slack covers that.
                let since = Int(interval.start.timeIntervalSince1970) - 86_400
                logResult = try gitProcess.run(["log", "--all", "-z", "--since=\(since)",
                                                "--format=%H%x1f%at%x1f%an%x1f%ae%x1f%s"], in: folder)
            } catch {
                warnings.append("git: could not run git in \(label)")
                continue
            }
            if logResult.timedOut {
                warnings.append("git: timed out reading \(label)")
                continue
            }
            if logResult.status != 0 {
                warnings.append("git: could not read history in \(label)")
            } else {
                for record in logResult.text.split(separator: "\0", omittingEmptySubsequences: true) {
                    let parts = record.split(separator: "\u{1f}", maxSplits: 4, omittingEmptySubsequences: false)
                    guard parts.count == 5, !parts[0].isEmpty,
                          let timestamp = Double(String(parts[1])) else {
                        skippedLines += 1
                        continue
                    }
                    let date = Date(timeIntervalSince1970: timestamp)
                    guard interval.contains(date) else { continue }
                    let authorName = String(parts[2])
                    let authorEmail = String(parts[3])
                    guard context.isMe(authorName) || context.isMe(authorEmail) else { continue }
                    let sha = String(parts[0])
                    let subject = String(parts[4])
                    let id = Evidence.id(.commit, sha)
                    let candidate = Evidence(id: id, kind: .commit, start: date, project: project,
                                             machine: madeHere.contains(sha) ? context.machine : Evidence.elsewhere,
                                             localDetail: subject.isEmpty ? nil : subject)
                    Self.add(candidate, to: &evidence)
                }
            }

            if skippedLines > 0 {
                warnings.append("git: skipped \(skippedLines) unreadable line(s) in \(label)")
            }
        }

        let all = evidence.values.sorted { a, b in
            if a.start != b.start { return a.start < b.start }
            return a.id < b.id
        }
        return ReaderResult(evidence: all, note: "\(repoCount) repos, \(all.count) events", warnings: warnings)
    }

    /// Merges the same commit seen in two clones: a named project beats a `repo:` fallback, and the
    /// clone whose reflog shows the commit being made says where it was made.
    private static func add(_ candidate: Evidence, to evidence: inout [String: Evidence]) {
        guard let existing = evidence[candidate.id] else {
            evidence[candidate.id] = candidate
            return
        }
        let machine = existing.machine == Evidence.elsewhere ? candidate.machine : existing.machine
        let existingIsFallback = existing.project?.hasPrefix("repo:") ?? true
        let candidateIsFallback = candidate.project?.hasPrefix("repo:") ?? true
        let best = existingIsFallback && !candidateIsFallback ? candidate : existing
        evidence[candidate.id] = Evidence(id: best.id, kind: best.kind, start: best.start, end: best.end,
                                          project: best.project, machine: machine, localDetail: best.localDetail)
    }

    private static func selectorTimestamp(_ selector: String) -> TimeInterval? {
        guard let range = selector.range(of: #"@\{\d+\}"#, options: .regularExpression) else { return nil }
        let digits = selector[range].dropFirst(2).dropLast(1)
        return Double(String(digits))
    }

    /// Commits made in linked worktrees. Each keeps its own HEAD log, which `git reflog --all` leaves out.
    private static func commitsMadeInWorktrees(of common: String) -> Set<String> {
        let folder = URL(fileURLWithPath: common).appendingPathComponent("worktrees", isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        var made = Set<String>()
        for name in names {
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("\(name)/logs/HEAD")) else { continue }
            // "<old> <new> <name> <email> <time> <zone>\t<subject>"
            for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
                let halves = line.split(separator: "\t", maxSplits: 1)
                let hashes = halves[0].split(separator: " ", maxSplits: 2)
                if halves.count == 2, hashes.count == 3, createsCommit(String(halves[1])) { made.insert(String(hashes[1])) }
            }
        }
        return made
    }

    /// Reflog entries that create the commit they name. "rebase (start)" and fast-forwards only move to one.
    private static func createsCommit(_ subject: String) -> Bool {
        subject.range(of: #"^(commit|cherry-pick|rebase.*\((pick|reword|edit|squash|fixup|continue)\)|(merge|pull).*: Merge made by)"#,
                      options: .regularExpression) != nil
    }

    private static func isGitAction(_ subject: String) -> Bool {
        let prefixes = ["checkout", "merge", "rebase", "pull", "cherry-pick", "reset",
                        "update by push", "push"]
        return prefixes.contains { subject.hasPrefix($0) }
    }

    private static func project(remote: String, relativeFolder: String, folder: URL,
                                matcher: ProjectMatcher) -> String {
        let folderPath = relativeFolder + "/"
        if let known = matcher.project(in: remote + " " + folderPath) { return known }
        if let name = Self.repoName(fromRemote: remote) { return "repo:" + name }
        let folderName = folder.lastPathComponent
        return "repo:" + (folderName.isEmpty ? "unknown" : folderName)
    }

    private static func sanitizeRemote(_ raw: String) -> String {
        var url = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return "" }
        url = url.replacingOccurrences(of: #"//[^/]*@"#, with: "//", options: .regularExpression)
        if !url.contains("://") {
            url = url.replacingOccurrences(of: #"^[^/@:]+@"#, with: "", options: .regularExpression)
        }
        if let cut = url.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            url = String(url[..<cut])
        }
        return url
    }

    private static func repoName(fromRemote remote: String) -> String? {
        let trimmed = remote.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let component = trimmed.split(whereSeparator: { $0 == "/" || $0 == ":" }).last else {
            return nil
        }
        var name = String(component)
        if name.lowercased().hasSuffix(".git") { name = String(name.dropLast(4)) }
        return name.isEmpty ? nil : name
    }
}

private struct RepoLocator {
    static let skipped: Set<String> = [
        "Library", "node_modules", ".Trash", ".cache", "Caches",
        ".oh-my-zsh", ".cargo", ".rustup", ".npm", ".nuget", ".codex", ".fresh", ".dotfiles",
        ".gradle", ".m2", ".yarn", ".build", "DerivedData",
        "Applications", "Pictures", "Music", "Movies", "bin", "obj",
    ]

    static let toolManaged: Set<String> = [
        ".codex", ".fresh", ".dotfiles", ".oh-my-zsh", ".cargo", ".rustup", ".npm", ".nuget",
        ".cache", "Caches", ".Trash", "Library", "node_modules",
    ]

    private static let entryKeys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]

    static func find(in home: URL) -> [URL] {
        var found: [URL] = []
        func visit(_ directory: URL, depth: Int) {
            if FileManager.default.fileExists(atPath: directory.appendingPathComponent(".git").path) {
                found.append(directory)
            }
            guard depth < 6 else { return }
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: Array(entryKeys), options: []) else { return }
            for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let name = entry.lastPathComponent
                if name == ".git" || skipped.contains(name) { continue }
                guard let values = try? entry.resourceValues(forKeys: entryKeys),
                      values.isDirectory == true, values.isSymbolicLink != true else { continue }
                visit(entry, depth: depth + 1)
            }
        }
        visit(home.standardizedFileURL, depth: 0)
        return found
    }

    static func relativePath(_ folder: URL, from home: URL) -> String {
        let homePath = home.standardizedFileURL.path
        let folderPath = folder.standardizedFileURL.path
        if folderPath == homePath { return "" }
        if folderPath.hasPrefix(homePath + "/") {
            return String(folderPath.dropFirst(homePath.count))
        }
        return folderPath
    }

    static func label(for folder: URL, home: URL) -> String {
        let relative = relativePath(folder, from: home)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return relative.isEmpty ? folder.lastPathComponent : relative
    }

    static func isToolManaged(_ path: String) -> Bool {
        let components = URL(fileURLWithPath: path).pathComponents
        return components.contains { toolManaged.contains($0) }
    }
}

struct GitResult: Sendable {
    let status: Int32
    let output: Data
    let timedOut: Bool

    var text: String { String(decoding: output, as: UTF8.self) }
}

private final class LockedData: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()

    func set(_ value: Data) {
        lock.lock()
        data = value
        lock.unlock()
    }

    func get() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}

struct GitProcess: Sendable {
    var executable = URL(fileURLWithPath: "/usr/bin/git")
    var timeout: TimeInterval = 30

    func run(_ arguments: [String], in directory: URL) throws -> GitResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--no-pager", "-C", directory.path] + arguments

        var environment = ProcessInfo.processInfo.environment
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["LC_ALL"] = "C"
        environment.removeValue(forKey: "GIT_DIR")
        environment.removeValue(forKey: "GIT_WORK_TREE")
        environment.removeValue(forKey: "GIT_COMMON_DIR")
        environment.removeValue(forKey: "GIT_INDEX_FILE")
        process.environment = environment

        let pipe = Pipe()
        let collector = LockedData()
        let readerDone = DispatchSemaphore(value: 0)
        let readHandle = pipe.fileHandleForReading
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        // Drain stdout while the process runs so a large log cannot fill the pipe and deadlock.
        DispatchQueue.global(qos: .userInitiated).async {
            let data = readHandle.readDataToEndOfFile()
            collector.set(data)
            readerDone.signal()
        }

        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do {
            try process.run()
        } catch {
            try? pipe.fileHandleForWriting.close()
            _ = readerDone.wait(timeout: .now() + 1)
            throw error
        }

        if exited.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            if exited.wait(timeout: .now() + 1) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 1)
            }
            _ = readerDone.wait(timeout: .now() + 1)
            return GitResult(status: -1, output: collector.get(), timedOut: true)
        }
        readerDone.wait()
        return GitResult(status: process.terminationStatus, output: collector.get(), timedOut: false)
    }
}
