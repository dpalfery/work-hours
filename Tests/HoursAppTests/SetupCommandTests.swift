import Foundation
import HoursApp
import HoursCore
import HoursStore
import XCTest

final class SetupCommandTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("SetupCommands-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let home { try? FileManager.default.removeItem(at: home) }
    }

    @discardableResult
    private func write(_ relative: String, _ text: String) throws -> URL {
        let url = home.appending(path: relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func writeSetup(_ setup: SetupFile, name: String = "setup.json") throws -> URL {
        let url = home.appending(path: name)
        try setup.encode().write(to: url)
        return url
    }

    private func calendar() -> Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(secondsFromGMT: 0)!
        return c
    }

    func testCheckPrintsProblemsWarningsAndExitsNonZeroOnlyForProblems() throws {
        let notes = home.appending(path: "Notes")
        try FileManager.default.createDirectory(at: notes, withIntermediateDirectories: true)
        let good = SetupFile(
            version: 1, me: ["tester"],
            projects: [ProjectDefinition(name: "LARK", patterns: ["lark"])],
            codes: [TimeCode(code: "LARK", name: "Lark")],
            sources: SourcesConfig(
                workday: Workday(days: Weekday.workdays, from: "08:00", to: "18:00"),
                transcripts: [TranscriptSource(name: "Calls", path: "~/Notes/{project}/calls/*.md")]
            )
        )
        let goodURL = try writeSetup(good, name: "good.json")
        let validResult = SetupCommandLogic.check(file: goodURL, home: home)
        XCTAssertEqual(validResult.exitCode, 0)
        XCTAssertFalse(validResult.text.contains("does not exist"))

        let missingFolder = SetupFile(
            version: 1,
            sources: SourcesConfig(documents: [DocumentSource(name: "Docs", path: "~/Missing")])
        )
        let missingURL = try writeSetup(missingFolder, name: "warning.json")
        let warningResult = SetupCommandLogic.check(file: missingURL, home: home)
        XCTAssertEqual(warningResult.exitCode, 0)
        XCTAssertTrue(warningResult.text.contains("warning: The folder for Docs does not exist on this Mac."))

        let bad = SetupFile(
            version: 1,
            sources: SourcesConfig(
                off: ["Nobody"],
                workday: Workday(days: [], from: "25:00", to: "x"),
                transcripts: [TranscriptSource(name: "Calls", path: "~/Notes/../secret/*.md")],
                timelines: [TimelineSource(name: "Journal", path: "~/Journal/{date}.md", heading: " ")]
            )
        )
        let badURL = try writeSetup(bad, name: "bad.json")
        let badResult = SetupCommandLogic.check(file: badURL, home: home)
        XCTAssertNotEqual(badResult.exitCode, 0)
        XCTAssertTrue(badResult.text.contains("Unknown reader turned off: Nobody"))
        XCTAssertTrue(badResult.text.contains(".."))
        XCTAssertTrue(badResult.text.contains("Bad working hours from time"))
        XCTAssertTrue(badResult.text.contains("Bad working hours to time"))
        XCTAssertTrue(badResult.text.contains("empty heading"))
    }

    func testTryRunsAgainstFixtureHomeAndHidesNoteTextAndSavesNothing() throws {
        let secretTitle = "Bluebird very secret title"
        let secretBody = "private transcript words 12345"
        try write("Library/CloudStorage/OneDrive-Contoso/Notes/LARK/calls/one.md", """
        ---
        date: 2026-12-22
        title: \(secretTitle)
        granola_id: gran-secret
        ---
        **Alice Example** (09:00): \(secretBody)
        **Bob Example** (09:05): More private words.
        """)
        try write("Library/CloudStorage/OneDrive-Contoso/Notes/PlainFolder/calls/plain.md", """
        ---
        date: 2026-12-22
        title: Another hidden title
        granola_id: gran-plain
        ---
        **Alice Example** (10:00): Secret plain words.
        """)
        let setup = SetupFile(
            version: 1, me: ["tester"],
            projects: [ProjectDefinition(name: "LARK", patterns: ["lark"])],
            codes: [TimeCode(code: "LARK", name: "Lark Insurance", projects: ["LARK"])],
            rules: [],
            sources: SourcesConfig(
                codeFolders: ["~/git"],
                workday: Workday(days: Weekday.workdays, from: "08:00", to: "18:00"),
                transcripts: [TranscriptSource(
                    name: "Calls",
                    path: "~/Library/CloudStorage/OneDrive-Contoso/Notes/{project}/calls/*.md"
                )]
            )
        )
        let setupURL = try writeSetup(setup)
        let now = try XCTUnwrap(calendar().date(from: DateComponents(year: 2026, month: 12, day: 22,
                                                                     hour: 23)))
        let result = SetupCommandLogic.tryRun(file: setupURL, days: 3, home: home, now: now,
                                              timeZone: TimeZone(secondsFromGMT: 0)!, machine: "TestMac")
        XCTAssertEqual(result.exitCode, 0)
        let text = result.text
        XCTAssertTrue(text.contains("Calls:"))
        XCTAssertTrue(text.contains("LARK"))
        XCTAssertTrue(text.contains("PlainFolder"))
        XCTAssertFalse(text.contains(secretTitle))
        XCTAssertFalse(text.contains(secretBody))
        XCTAssertFalse(text.contains("Another hidden title"))
        XCTAssertFalse(text.contains("Alice"))
        XCTAssertFalse(text.contains("Example"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: AppPaths.storeURL(home: home).path))
    }

    func testScanFindsLikelySourcesAndPrintsNamesAndCountsOnly() throws {
        try FileManager.default.createDirectory(at: home.appending(path: "git/demo/.git"),
                                                withIntermediateDirectories: true)
        try write("Notes/Journal/2026-12-03-journal.md", "private note text ABOUT SECRETS")
        try write("Library/CloudStorage/OneDrive-Contoso/Notes/Journal/2026-12-03.md", "secret too")
        try FileManager.default.createDirectory(at: home.appending(path: "Library/Mobile Documents"),
                                                withIntermediateDirectories: true)

        let result = SetupCommandLogic.scan(home: home)
        XCTAssertEqual(result.exitCode, 0)
        let text = result.text
        XCTAssertTrue(text.contains("Code folder: git (1 repositories)"))
        XCTAssertTrue(text.contains("Sync folder: ~/Library/CloudStorage/OneDrive-Contoso"))
        XCTAssertTrue(text.contains("Notes folder: ~/Notes/Journal (1 dated files)"))
        XCTAssertTrue(text.contains("Notes folder: ~/Library/CloudStorage/OneDrive-Contoso/Notes/Journal (1 dated files)"))
        XCTAssertFalse(text.contains("ABOUT SECRETS"))
        XCTAssertFalse(text.contains("secret too"))
    }

    func testScanLeavesOutLinksRepositoriesAndOtherDatedFiles() throws {
        try write("Notes/2026-12-03.md", "x")
        try write("Notes/2026-12-03.png", "x")
        try write("Work/tool/2026-12-03.md", "x")
        try write("Work/tool/.git/HEAD", "x")
        try FileManager.default.createSymbolicLink(at: home.appending(path: "Linked"),
                                                   withDestinationURL: home.appending(path: "Notes"))
        XCTAssertEqual(SetupCommandLogic.scan(home: home).lines, ["Notes folder: ~/Notes (1 dated files)"])

        let linked = SetupFile(version: 1, sources: SourcesConfig(
            documents: [DocumentSource(name: "Documents", path: "~/Linked")]))
        let result = try SetupCommandLogic.check(file: writeSetup(linked), home: home)
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertTrue(result.text.contains("is a link to another folder"), result.text)
    }

    /// Runs the real command, because the logic tests cannot see how its arguments are read.
    func testTheCommandLineReachesEachSetupCommand() throws {
        let tool = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appending(path: "hoursctl")
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: tool.path), "hoursctl is not built")
        let file = try writeSetup(SetupFile(version: 1, projects: [ProjectDefinition(name: "LARK", patterns: ["lark"])]))
        func run(_ arguments: String...) throws -> (text: String, code: Int32) {
            let process = Process()
            process.executableURL = tool
            process.arguments = ["--home", home.path] + arguments
            let output = Pipe()
            process.standardOutput = output
            try process.run()
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return (String(decoding: data, as: UTF8.self), process.terminationStatus)
        }
        let check = try run("setup", "check", file.path)
        XCTAssertEqual(check.text, "No problems.\n")
        XCTAssertEqual(check.code, 0)
        XCTAssertTrue(try run("setup", "try", file.path, "2").text.contains("Hours by code and project"))
        XCTAssertEqual(try run("setup", "scan").text, "No likely sources found.\n")
        XCTAssertEqual(try run("setup", "export").code, 1)
        XCTAssertEqual(try run("setup").code, 2)
    }

    func testExportReadsTheRunningStoreReadOnly() async throws {
        let storeURL = AppPaths.storeURL(home: home)
        let store = try HoursStore(url: storeURL, machine: "TestMac")
        let rule = Rule(id: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!,
                        name: "LARK daytime", match: .init(projects: ["LARK"]),
                        when: .init(days: Weekday.workdays, from: "09:00", to: "17:00"),
                        assign: [.init(code: "LARK")])
        try await store.importSetup(SetupFile(
            version: 1, me: ["rivera"],
            projects: [ProjectDefinition(name: "LARK", patterns: ["lark"])],
            codes: [TimeCode(code: "LARK", name: "Lark Insurance", projects: ["LARK"])],
            rules: [rule],
            sources: SourcesConfig(
                off: ["Copilot"], codeFolders: ["~/code"],
                workday: Workday(days: [.mon, .tue], from: "09:00", to: "17:00")
            )
        ))
        try await store.saveSourcesConfig(SourcesConfig(
            off: ["Copilot"], codeFolders: ["~/code"],
            transcripts: [TranscriptSource(name: "Calls", path: "~/Notes/{project}/*.md")],
            documents: [DocumentSource(name: "Docs", path: "~/Documents")]
        ))
        // The writable store is still open, as the running app's store would be.
        let result = await SetupCommandLogic.export(home: home, me: ["rivera"])
        XCTAssertEqual(result.exitCode, 0)
        let decoded = try SetupFile.decode(Data(result.text.utf8))
        XCTAssertEqual(decoded.me, ["rivera"])
        XCTAssertEqual(decoded.projects, [ProjectDefinition(name: "LARK", patterns: ["lark"])])
        XCTAssertEqual(decoded.codes?.map(\.code), ["LARK"])
        XCTAssertEqual(decoded.rules, [rule])
        XCTAssertEqual(decoded.sources?.workday, Workday(days: [.mon, .tue], from: "09:00", to: "17:00"))
        XCTAssertEqual(decoded.sources?.offList, ["Copilot"])
        XCTAssertEqual(decoded.sources?.codeFolderList, ["~/code"])
        XCTAssertEqual(decoded.sources?.transcriptList.map(\.name), ["Calls"])
        XCTAssertEqual(decoded.sources?.documentList.map(\.name), ["Docs"])

        let missingHome = home.appending(path: "empty-home")
        try FileManager.default.createDirectory(at: missingHome, withIntermediateDirectories: true)
        let missing = await SetupCommandLogic.export(home: missingHome)
        XCTAssertNotEqual(missing.exitCode, 0)
    }
}
