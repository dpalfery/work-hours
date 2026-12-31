import XCTest
import HoursCore
@testable import GitReader

final class GitReaderTests: XCTestCase {
    private var root: URL!
    private var home: URL!
    /// A fixed minute boundary, well in the past so git's own current-time reflog entries fall outside test intervals.
    private let base = 1_600_000_020

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("GitReaderTests-\(UUID().uuidString)", isDirectory: true)
        home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? FileManager.default.removeItem(at: root) }
    }

    // MARK: - Tests

    func testTwoClonesShareCommitsOnce() throws {
        let source = root.appendingPathComponent("source", isDirectory: true)
        try makeRepo(at: source)
        let sha1 = try commit("first commit", in: source, at: base)
        let sha2 = try commit("second commit", in: source, at: base + 60)

        let projects = home.appendingPathComponent("projects", isDirectory: true)
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        let cloneA = projects.appendingPathComponent("cloneA", isDirectory: true)
        let cloneB = projects.appendingPathComponent("cloneB", isDirectory: true)
        try git(["clone", "-q", source.path, cloneA.path], in: root)
        try git(["clone", "-q", source.path, cloneB.path], in: root)
        for clone in [cloneA, cloneB] {
            try git(["remote", "set-url", "origin", "https://example.com/acme/paper-boat.git"], in: clone)
        }

        let interval = DateInterval(start: Date(timeIntervalSince1970: TimeInterval(base - 60)),
                                    end: Date(timeIntervalSince1970: TimeInterval(base + 120)))
        let result = try GitReader().read(interval, context: context())

        let commits = result.evidence.filter { $0.kind == .commit }
        XCTAssertEqual(commits.count, 2)
        XCTAssertEqual(Set(commits.map(\.id)), [Evidence.id(.commit, sha1), Evidence.id(.commit, sha2)])
        XCTAssertEqual(Set(commits.map(\.localDetail)), ["first commit", "second commit"])
        XCTAssertTrue(commits.allSatisfy { $0.project == "paper-boat" })
        XCTAssertTrue(commits.allSatisfy { $0.machine == Evidence.elsewhere }, "clones only received these")
        XCTAssertEqual(commits.first { $0.localDetail == "first commit" }?.start,
                       Date(timeIntervalSince1970: TimeInterval(base)))
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        XCTAssertEqual(result.note, "2 repos, 2 events")
    }

    func testCommitMadeHereKeepsItsMacEvenWhenAnotherCloneFetchedIt() throws {
        let made = home.appendingPathComponent("b-made", isDirectory: true)
        try makeRepo(at: made)
        try commit("made here", in: made, at: base)
        try git(["clone", "-q", made.path, home.appendingPathComponent("a-clone").path], in: root)
        let interval = DateInterval(start: Date(timeIntervalSince1970: TimeInterval(base - 60)), duration: 120)
        let commits = try GitReader().read(interval, context: context()).evidence.filter { $0.kind == .commit }
        XCTAssertEqual(commits.map(\.machine), ["mac-a"])
    }

    func testWorktreeSharesCommonDirectory() throws {
        let repo = home.appendingPathComponent("repos/demo", isDirectory: true)
        try makeRepo(at: repo)
        let mainSHA = try commit("main work", in: repo, at: base)
        try git(["remote", "add", "origin", "https://example.com/acme/paper-boat.git"], in: repo)

        let worktrees = home.appendingPathComponent("worktrees", isDirectory: true)
        try FileManager.default.createDirectory(at: worktrees, withIntermediateDirectories: true)
        let wt = worktrees.appendingPathComponent("demo-feature", isDirectory: true)
        try git(["worktree", "add", "-q", "-b", "feature", wt.path], in: repo)
        let gitEntry = wt.appendingPathComponent(".git")
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: gitEntry.path, isDirectory: &isDirectory))
        XCTAssertFalse(isDirectory.boolValue)
        let featureSHA = try commit("feature work", in: wt, at: base + 120)

        let interval = DateInterval(start: Date(timeIntervalSince1970: TimeInterval(base - 60)),
                                    end: Date(timeIntervalSince1970: TimeInterval(base + 180)))
        let result = try GitReader().read(interval, context: context())

        let commits = result.evidence.filter { $0.kind == .commit }
        XCTAssertEqual(commits.count, 2)
        XCTAssertEqual(Set(commits.map(\.id)), [Evidence.id(.commit, mainSHA), Evidence.id(.commit, featureSHA)])
        XCTAssertTrue(commits.allSatisfy { $0.project == "paper-boat" })
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        XCTAssertEqual(result.note, "1 repos, 2 events")
    }

    func testDetachedWorktreeCommitsAndMergesAreMadeHere() throws {
        let repo = home.appendingPathComponent("repos/demo", isDirectory: true)
        try makeRepo(at: repo)
        _ = try commit("base", in: repo, at: base)
        let folder = home.appendingPathComponent("worktrees", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let wt = folder.appendingPathComponent("detached", isDirectory: true)
        try git(["worktree", "add", "-q", "--detach", wt.path], in: repo)
        let side = try commit("side", in: wt, at: base + 60)
        _ = try commit("main", in: repo, at: base + 120)
        try git(["merge", "-q", "--no-ff", "-m", "join", side], in: repo)

        let interval = DateInterval(start: Date(timeIntervalSince1970: TimeInterval(base - 60)), end: Date() + 60)
        let commits = try GitReader().read(interval, context: context(machine: "mac-a")).evidence.filter { $0.kind == .commit }
        XCTAssertEqual(commits.count, 4)
        XCTAssertEqual(Set(commits.map(\.machine)), ["mac-a"])
    }

    func testAuthorIdentityFiltersCommits() throws {
        let repo = home.appendingPathComponent("repos/identity", isDirectory: true)
        try makeRepo(at: repo)
        let byName = try commit("by name", in: repo, at: base)
        _ = try commit("not me", in: repo, at: base + 60, authorName: "Bob", authorEmail: "bob@example.org")
        let byEmail = try commit("by email", in: repo, at: base + 120,
                                 authorName: "Bob", authorEmail: "alice.Rivera@example.org")
        let byLocalIdentity = try commit("by local identity", in: repo, at: base + 180)

        let interval = DateInterval(start: Date(timeIntervalSince1970: TimeInterval(base - 60)),
                                    end: Date(timeIntervalSince1970: TimeInterval(base + 240)))
        let result = try GitReader().read(interval, context: context())

        let commits = result.evidence.filter { $0.kind == .commit }
        XCTAssertEqual(Set(commits.map(\.id)), [Evidence.id(.commit, byName), Evidence.id(.commit, byEmail),
                                               Evidence.id(.commit, byLocalIdentity)])
        XCTAssertEqual(Set(commits.map(\.localDetail)), ["by name", "by email", "by local identity"])
        XCTAssertFalse(commits.contains { $0.localDetail == "not me" })
    }

    func testProjectResolutionAndCredentialStripping() throws {
        let matcher = ProjectMatcher([
            ProjectDefinition(name: "Leaked", patterns: ["s3cr3t", "hunter2", "alice:", "bob:"]),
            ProjectDefinition(name: "Known", patterns: ["example\\.com/known", "/Code/knownfolder/"]),
        ])

        let widget = home.appendingPathComponent("repos/widget", isDirectory: true)
        try makeRepo(at: widget)
        let widgetSHA = try commit("widget commit", in: widget, at: base)
        try git(["remote", "add", "origin", "https://alice:s3cr3t@example.com/org/widget.git"], in: widget)

        let knownRemote = home.appendingPathComponent("repos/knownRemote", isDirectory: true)
        try makeRepo(at: knownRemote)
        let knownRemoteSHA = try commit("known remote commit", in: knownRemote, at: base)
        try git(["remote", "add", "origin", "https://bob:hunter2@example.com/known/thing.git"], in: knownRemote)

        let knownFolder = home.appendingPathComponent("Code/knownfolder/app", isDirectory: true)
        try makeRepo(at: knownFolder)
        let knownFolderSHA = try commit("known folder commit", in: knownFolder, at: base)

        let plain = home.appendingPathComponent("repos/plain-project", isDirectory: true)
        try makeRepo(at: plain)
        let plainSHA = try commit("plain commit", in: plain, at: base)

        let interval = DateInterval(start: Date(timeIntervalSince1970: TimeInterval(base - 60)),
                                    end: Date(timeIntervalSince1970: TimeInterval(base + 60)))
        let result = try GitReader().read(interval, context: context(matcher: matcher))

        let byID = Dictionary(uniqueKeysWithValues: result.evidence.filter { $0.kind == .commit }.map { ($0.id, $0) })
        XCTAssertEqual(byID[Evidence.id(.commit, widgetSHA)]?.project, "repo:widget")
        XCTAssertEqual(byID[Evidence.id(.commit, knownRemoteSHA)]?.project, "Known")
        XCTAssertEqual(byID[Evidence.id(.commit, knownFolderSHA)]?.project, "Known")
        XCTAssertEqual(byID[Evidence.id(.commit, plainSHA)]?.project, "repo:plain-project")

        let dump = result.evidence.map { "\($0.id) \($0.kind.rawValue) \($0.project ?? "") \($0.localDetail ?? "")" }
            .joined(separator: "\n") + "\n" + result.note + "\n" + result.warnings.joined(separator: "\n")
        XCTAssertFalse(dump.contains("s3cr3t"))
        XCTAssertFalse(dump.contains("hunter2"))
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
    }

    func testEmptyRepositoryHasNoWarnings() throws {
        let empty = home.appendingPathComponent("repos/empty", isDirectory: true)
        try makeRepo(at: empty)

        let interval = DateInterval(start: Date(timeIntervalSince1970: TimeInterval(base - 60)),
                                    end: Date(timeIntervalSince1970: TimeInterval(base + 60)))
        let result = try GitReader().read(interval, context: context())

        XCTAssertTrue(result.evidence.isEmpty)
        XCTAssertTrue(result.warnings.isEmpty, "\(result.warnings)")
        XCTAssertEqual(result.note, "1 repos, 0 events")
    }

    func testCorruptRepositoryWarnsAndGoodRepositoryIsStillRead() throws {
        let good = home.appendingPathComponent("repos/good", isDirectory: true)
        try makeRepo(at: good)
        let sha = try commit("good commit", in: good, at: base)

        let broken = home.appendingPathComponent("repos/broken", isDirectory: true)
        let brokenGit = broken.appendingPathComponent(".git", isDirectory: true)
        try FileManager.default.createDirectory(at: brokenGit, withIntermediateDirectories: true)
        try "garbage-content".write(to: brokenGit.appendingPathComponent("HEAD"), atomically: true, encoding: .utf8)

        let interval = DateInterval(start: Date(timeIntervalSince1970: TimeInterval(base - 60)),
                                    end: Date(timeIntervalSince1970: TimeInterval(base + 60)))
        let result = try GitReader().read(interval, context: context())

        XCTAssertEqual(result.evidence.map(\.id), [Evidence.id(.commit, sha)])
        XCTAssertEqual(result.evidence.first?.project, "repo:good")
        XCTAssertFalse(result.warnings.isEmpty)
        XCTAssertTrue(result.warnings.contains { $0.contains("broken") }, "\(result.warnings)")
        XCTAssertFalse(result.warnings.joined().contains("garbage-content"))
    }

    func testIntervalEdges() throws {
        let repo = home.appendingPathComponent("repos/edges", isDirectory: true)
        try makeRepo(at: repo)
        let before = try commit("before", in: repo, at: base - 1)
        let atStart = try commit("at start", in: repo, at: base)
        let middle = try commit("middle", in: repo, at: base + 300)
        let atEnd = try commit("at end", in: repo, at: base + 600)
        let after = try commit("after", in: repo, at: base + 601)

        let interval = DateInterval(start: Date(timeIntervalSince1970: TimeInterval(base)),
                                    end: Date(timeIntervalSince1970: TimeInterval(base + 600)))
        let result = try GitReader().read(interval, context: context())

        let commits = result.evidence.filter { $0.kind == .commit }
        XCTAssertEqual(commits.count, 3)
        XCTAssertEqual(Set(commits.map(\.id)), [Evidence.id(.commit, atStart), Evidence.id(.commit, middle),
                                               Evidence.id(.commit, atEnd)])
        XCTAssertFalse(commits.contains { $0.id == Evidence.id(.commit, before) })
        XCTAssertFalse(commits.contains { $0.id == Evidence.id(.commit, after) })
    }

    func testReflogActionsCollapsePerProjectPerMinute() throws {
        let repo1 = home.appendingPathComponent("repos/actions1", isDirectory: true)
        try makeRepo(at: repo1)
        try git(["remote", "add", "origin", "https://example.com/acme/paper-boat.git"], in: repo1)
        let initial = try commit("initial", in: repo1, at: base)
        try git(["branch", "other"], in: repo1)
        try git(["checkout", "-q", "other"], in: repo1, date: base + 70)
        try git(["checkout", "-q", "main"], in: repo1, date: base + 95)
        try git(["checkout", "-q", "other"], in: repo1, date: base + 180)
        try git(["checkout", "-q", "main"], in: repo1, date: base + 200)

        let syntheticEntries: [(Int, String)] = [
            (base + 300, "fetch origin: fast-forward"),
            (base + 360, "update by push"),
            (base + 420, "cherry-pick: pick something"),
            (base + 480, "reset: moving to HEAD~1"),
            (base + 540, "merge other: Fast-forward"),
            (base + 600, "rebase (finish): returning to refs/heads/main"),
            (base + 660, "commit: ignored"),
            (base + 720, "push"),
            (base + 780, "branch: Created from HEAD"),
        ]
        let synthetic = syntheticEntries.map {
            "\(String(repeating: "0", count: 40)) \(initial) Alice Rivera <alice@example.com> \($0.0) +0000\t\($0.1)\n"
        }.joined()
        let headLog = repo1.appendingPathComponent(".git/logs/HEAD")
        let existing = (try? String(contentsOf: headLog, encoding: .utf8)) ?? ""
        try (existing + synthetic).write(to: headLog, atomically: true, encoding: .utf8)

        let repo2 = home.appendingPathComponent("repos/actions2", isDirectory: true)
        try makeRepo(at: repo2)
        try git(["remote", "add", "origin", "https://example.com/acme/paper-boat.git"], in: repo2)
        _ = try commit("other initial", in: repo2, at: base)
        try git(["branch", "other"], in: repo2)
        try git(["checkout", "-q", "other"], in: repo2, date: base + 75)

        let interval = DateInterval(start: Date(timeIntervalSince1970: TimeInterval(base)),
                                    end: Date(timeIntervalSince1970: TimeInterval(base + 900)))
        let result = try GitReader().read(interval, context: context(machine: "mac-a"))

        let actions = result.evidence.filter { $0.kind == .gitAction }
        let buckets = [base + 60, base + 180, base + 360, base + 420, base + 480, base + 540, base + 600, base + 720]
        XCTAssertEqual(actions.count, buckets.count)
        XCTAssertEqual(Set(actions.map(\.start)), Set(buckets.map { Date(timeIntervalSince1970: TimeInterval($0)) }))
        XCTAssertEqual(Set(actions.map(\.id)),
                       Set(buckets.map { Evidence.id(.gitAction, "paper-boat", String($0), "mac-a") }))
        XCTAssertTrue(actions.allSatisfy { $0.project == "paper-boat" && $0.machine == "mac-a" })

        let otherMachine = try GitReader().read(interval, context: context(machine: "mac-b"))
        XCTAssertEqual(Set(otherMachine.evidence.filter { $0.kind == .gitAction }.map(\.id)),
                       Set(buckets.map { Evidence.id(.gitAction, "paper-boat", String($0), "mac-b") }))
    }

    func testSkipsIgnoredFoldersAndTooDeepRepositories() throws {
        let valid = home.appendingPathComponent("repos/valid", isDirectory: true)
        try makeRepo(at: valid)
        let validSHA = try commit("valid commit", in: valid, at: base)

        for skippedName in ["Library", "node_modules", ".Trash", ".cache", ".codex", ".fresh", ".dotfiles",
                            ".oh-my-zsh", ".cargo"] {
            let skipped = home.appendingPathComponent("\(skippedName)/hidden-repo", isDirectory: true)
            try makeRepo(at: skipped)
            _ = try commit("hidden commit", in: skipped, at: base)
        }

        let depthSix = home.appendingPathComponent("a/b/c/d/e/f", isDirectory: true)
        try makeRepo(at: depthSix)
        let depthSixSHA = try commit("depth six commit", in: depthSix, at: base)

        let depthSeven = home.appendingPathComponent("a/b/c/d/e/f/g", isDirectory: true)
        try makeRepo(at: depthSeven)
        _ = try commit("depth seven commit", in: depthSeven, at: base)

        let interval = DateInterval(start: Date(timeIntervalSince1970: TimeInterval(base - 60)),
                                    end: Date(timeIntervalSince1970: TimeInterval(base + 60)))
        let result = try GitReader().read(interval, context: context())

        let commits = result.evidence.filter { $0.kind == .commit }
        XCTAssertEqual(Set(commits.map(\.id)), [Evidence.id(.commit, validSHA), Evidence.id(.commit, depthSixSHA)])
        XCTAssertFalse(commits.contains { $0.localDetail == "hidden commit" })
        XCTAssertFalse(commits.contains { $0.localDetail == "depth seven commit" })
    }

    func testEmptyMeReturnsNoCommitsAndWarns() throws {
        let repo = home.appendingPathComponent("repos/no-identity", isDirectory: true)
        try makeRepo(at: repo)
        let made = try commit("mine", in: repo, at: base)
        let interval = DateInterval(start: Date(timeIntervalSince1970: TimeInterval(base - 60)),
                                    end: Date(timeIntervalSince1970: TimeInterval(base + 60)))
        let result = try GitReader().read(interval, context: context(me: []))
        let commits = result.evidence.filter { $0.kind == .commit }
        XCTAssertTrue(commits.isEmpty)
        XCTAssertFalse(commits.contains { $0.id == Evidence.id(.commit, made) })
        XCTAssertTrue(result.warnings.contains("Add your name in Settings so your commits count"))
    }

    // MARK: - Fixtures

    private func context(machine: String = "mac-a", me: [String] = ["Rivera"],
                         matcher: ProjectMatcher = ProjectMatcher(TestSetup.projects)) -> ReaderContext {
        ReaderContext(home: home, machine: machine, matcher: matcher, me: me,
                      timeZone: TimeZone(secondsFromGMT: 0) ?? .current)
    }

    private struct GitFailure: Error, CustomStringConvertible {
        let message: String
        var description: String { message }
    }

    @discardableResult
    private func git(_ arguments: [String], in directory: URL, date: Int? = nil,
                     env extra: [String: String] = [:]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["-C", directory.path] + arguments

        var env = ProcessInfo.processInfo.environment
        for key in ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR",
                    "GIT_AUTHOR_NAME", "GIT_AUTHOR_EMAIL", "GIT_COMMITTER_NAME", "GIT_COMMITTER_EMAIL",
                    "GIT_AUTHOR_DATE", "GIT_COMMITTER_DATE"] {
            env.removeValue(forKey: key)
        }
        env["GIT_CONFIG_GLOBAL"] = "/dev/null"
        env["GIT_CONFIG_NOSYSTEM"] = "1"
        env["GIT_TERMINAL_PROMPT"] = "0"
        if let date {
            env["GIT_AUTHOR_DATE"] = "\(date) +0000"
            env["GIT_COMMITTER_DATE"] = "\(date) +0000"
        }
        for (key, value) in extra { env[key] = value }
        process.environment = env

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let output = String(decoding: data, as: UTF8.self)
        if process.terminationStatus != 0 {
            throw GitFailure(message: "git \(arguments.joined(separator: " ")) failed (\(process.terminationStatus)): \(output)")
        }
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func makeRepo(at url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try git(["init", "-q", "-b", "main"], in: url)
        try git(["config", "user.name", "Alice Rivera"], in: url)
        try git(["config", "user.email", "alice@example.com"], in: url)
        try git(["config", "commit.gpgsign", "false"], in: url)
    }

    @discardableResult
    private func commit(_ message: String, in repo: URL, at date: Int,
                        authorName: String? = nil, authorEmail: String? = nil) throws -> String {
        let file = repo.appendingPathComponent("file-\(UUID().uuidString)")
        try "\(message)\n".write(to: file, atomically: true, encoding: .utf8)
        try git(["add", "--", file.lastPathComponent], in: repo)
        var extra: [String: String] = [:]
        if let authorName { extra["GIT_AUTHOR_NAME"] = authorName }
        if let authorEmail { extra["GIT_AUTHOR_EMAIL"] = authorEmail }
        try git(["commit", "-q", "-m", message], in: repo, date: date, env: extra)
        return try git(["rev-parse", "HEAD"], in: repo)
    }
}
