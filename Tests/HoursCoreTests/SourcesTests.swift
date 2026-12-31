import Foundation
import XCTest
@testable import HoursCore

final class SourcesTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("SourcesTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let home { try? FileManager.default.removeItem(at: home) }
    }

    @discardableResult
    private func write(_ relative: String, _ text: String = "x") throws -> URL {
        let url = home.appending(path: relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    // MARK: - Path patterns

    func testPatternMatchesSpacesDotsSeveralStarsProjectAndDate() throws {
        try write("Notes/Bluebird/calls/2026-12-03 call notes.final.md")
        try write("Notes/Bluebird/calls/other.md")
        try write("Notes/Bluebird/calls/2026-12-04.md")
        try write("Notes/Harbor/calls/2026-12-03.md")

        let pattern = PathPattern("~/Notes/{project}/calls/{date} *.*.md")
        let matches = pattern.matchFiles(in: home)
        XCTAssertEqual(matches.count, 1)
        XCTAssertEqual(matches.first?.projectFolder, "Bluebird")
        XCTAssertEqual(matches.first?.date, "2026-12-03")
        XCTAssertEqual(matches.first?.relativePath, "Bluebird/calls/2026-12-03 call notes.final.md")
        XCTAssertEqual(matches.first?.projectText, "Notes/Bluebird/")

        let stars = PathPattern("~/Notes/{project}/calls/*.*.md").matchFiles(in: home)
        XCTAssertEqual(stars.map(\.url.lastPathComponent), ["2026-12-03 call notes.final.md"])

        let twoStars = PathPattern("~/Notes/*/*/*.md").matchFiles(in: home)
        XCTAssertEqual(twoStars.count, 4)
    }

    func testPatternRejectsParentTraversalAndBadPlaceholders() {
        XCTAssertNotNil(PathPattern.problem(in: ""))
        XCTAssertNotNil(PathPattern.problem(in: "Notes/x"))
        XCTAssertNotNil(PathPattern.problem(in: "~/Notes/../secret/*.md"))
        XCTAssertNotNil(PathPattern.problem(in: "~/Notes/{client}/*.md"))
        XCTAssertNotNil(PathPattern.problem(in: "~/Notes/{project/*.md"))
        XCTAssertNotNil(PathPattern.problem(in: "~/Notes/project}/*.md"))
        XCTAssertNil(PathPattern.problem(in: "~/Notes/{project}/calls/{date}.md"))
        XCTAssertEqual(PathPattern("~/Notes/../secret/*.md").matchFiles(in: home).count, 0)
    }

    func testPatternDoesNotFollowSymbolicLinksOrMatchHiddenEntries() throws {
        let outside = FileManager.default.temporaryDirectory
            .appendingPathComponent("SourcesTestsOutside-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try Data("secret".utf8).write(to: outside.appendingPathComponent("secret.md"))
        try write("Notes/Real/note.md")
        try write("Notes/Real/.hidden.md")
        try FileManager.default.createSymbolicLink(at: home.appending(path: "Notes/Linked"),
                                                   withDestinationURL: outside)
        try FileManager.default.createSymbolicLink(at: home.appending(path: "Notes/Real/linked.md"),
                                                   withDestinationURL: outside.appendingPathComponent("secret.md"))

        let matches = PathPattern("~/Notes/{project}/*.md").matchFiles(in: home)
        XCTAssertEqual(matches.map(\.url.lastPathComponent), ["note.md"])
        XCTAssertEqual(matches.map(\.projectFolder), ["Real"])
    }

    func testPatternStaysInsideHomeFolder() throws {
        try write("Notes/Inside/a.md")
        let sibling = home.deletingLastPathComponent()
            .appendingPathComponent("SourcesTestsSibling-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sibling) }
        try Data("x".utf8).write(to: sibling.appendingPathComponent("a.md"))
        let matches = PathPattern("~/Notes/*/a.md").matchFiles(in: home)
        XCTAssertEqual(matches.map(\.url.lastPathComponent), ["a.md"])
        XCTAssertEqual(matches.map(\.relativePath), ["Inside/a.md"])
    }

    func testPatternMatchesFoldersWithWildcardForDocuments() throws {
        try write("Library/CloudStorage/OneDrive-Contoso/plan.md")
        try write("Library/CloudStorage/OneDrive - Other/plan.md")
        try write("Library/CloudStorage/NotOneDrive/plan.md")
        let matches = PathPattern("~/Library/CloudStorage/OneDrive*").matchDirectories(in: home)
        XCTAssertEqual(Set(matches.map(\.url.lastPathComponent)), ["OneDrive-Contoso", "OneDrive - Other"])
    }

    func testAnotherDriveWorksButLinksOutsideHomeAreNotFollowed() throws {
        // The real path, because the temporary folder itself is reached through a link.
        let real = try XCTUnwrap(realpath(FileManager.default.temporaryDirectory.path, nil).map { pointer -> String in
            defer { free(pointer) }
            return String(cString: pointer)
        })
        let drive = URL(fileURLWithPath: real).appendingPathComponent("SourcesTestsDrive-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: drive) }
        try FileManager.default.createDirectory(at: drive.appending(path: "Notes"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: drive.appending(path: "Notes/a.md"))
        try FileManager.default.createSymbolicLink(at: drive.appending(path: "Link"),
                                                   withDestinationURL: drive.appending(path: "Notes"))
        XCTAssertEqual(PathPattern(drive.path + "/Notes/*.md").matchFiles(in: home).count, 1)
        XCTAssertEqual(PathPattern(drive.path + "/Link/*.md").matchFiles(in: home).count, 0)
    }

    // MARK: - Configuration

    func testDecodeDefaultsAndUnknownKeys() throws {
        let json = """
        {
          "version": 1,
          "sources": {
            "transcripts": [{ "name": "Calls", "path": "~/Notes/{project}/calls/*.md" }],
            "timelines": [{ "name": "Journal", "path": "~/Notes/{date}.md", "heading": "Timeline" }],
            "documents": [{ "name": "Docs", "path": "~/Documents" }],
            "laterField": true
          }
        }
        """
        let setup = try SetupFile.decode(Data(json.utf8))
        let sources = try XCTUnwrap(setup.sources)
        XCTAssertEqual(sources.transcriptList.first?.dateField, "date")
        XCTAssertEqual(sources.transcriptList.first?.idField, "granola_id")
        XCTAssertEqual(sources.timelineList.first?.counts, .attended)
        XCTAssertEqual(sources.timelineList.first?.projectFields, TimelineSource.defaultProjectFields)
        XCTAssertEqual(sources.documentList.first?.types, DocumentSource.defaultTypes)
        XCTAssertEqual(sources.documentList.first?.sharedFolders, [])
        XCTAssertEqual(sources.workdayValue, Workday.default)
        XCTAssertEqual(sources.codeFolderList, SourcesConfig.defaultCodeFolders)
        XCTAssertTrue(sources.offList.isEmpty)
    }

    func testMergeReplacesOnlyPresentParts() {
        let current = SourcesConfig(off: ["Copilot"], codeFolders: ["~/code"], workday: Workday(),
                                    transcripts: [TranscriptSource(name: "Calls", path: "~/a/*.md")],
                                    timelines: [TimelineSource(name: "Journal", path: "~/j/{date}.md",
                                                               heading: "Timeline")])
        let incoming = SourcesConfig(workday: Workday(days: [.mon], from: "09:00", to: "17:00"),
                                     documents: [DocumentSource(name: "Docs", path: "~/Documents")])
        let merged = current.merging(incoming)
        XCTAssertEqual(merged.off, ["Copilot"])
        XCTAssertEqual(merged.codeFolders, ["~/code"])
        XCTAssertEqual(merged.transcriptList.map(\.name), ["Calls"])
        XCTAssertEqual(merged.timelineList.map(\.name), ["Journal"])
        XCTAssertEqual(merged.documentList.map(\.name), ["Docs"])
        XCTAssertEqual(merged.workday?.from, "09:00")
        XCTAssertEqual(merged.perMac.workday, nil)
    }

    func testWorkdayDefaultsAndPartialDecode() throws {
        let decoded = try JSONDecoder().decode(Workday.self, from: Data(#"{"from":"09:00"}"#.utf8))
        XCTAssertEqual(decoded.days, Weekday.workdays)
        XCTAssertEqual(decoded.from, "09:00")
        XCTAssertEqual(decoded.to, "18:00")
        let data = try SetupFile(version: 1, sources: SourcesConfig(
            workday: Workday(days: [.mon, .tue], from: "07:30", to: "16:00")
        )).encode()
        let round = try SetupFile.decode(data)
        XCTAssertEqual(round.sources?.workday, Workday(days: [.mon, .tue], from: "07:30", to: "16:00"))
    }

    func testValidationListsProblemsAndMissingFoldersAreWarnings() throws {
        try FileManager.default.createDirectory(at: home.appending(path: "Notes"),
                                                withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: home.appending(path: "Other"),
                                                withIntermediateDirectories: true)
        let sources = SourcesConfig(
            off: ["Nobody"],
            codeFolders: ["~/git", "../outside"],
            workday: Workday(days: [], from: "25:00", to: "noon"),
            transcripts: [
                TranscriptSource(name: "Calls", path: "~/Notes/{project}/*.md"),
                TranscriptSource(name: "Calls", path: "~/Other/*.md"),
                TranscriptSource(name: "Broken", path: "~/Notes/../secret/*.md"),
                TranscriptSource(name: "Empty", path: ""),
            ],
            timelines: [TimelineSource(name: "Journal", path: "~/Journal/{date}.md", heading: " ")],
            documents: [DocumentSource(name: "Docs", path: "~/MissingFolder")]
        )
        let problems = SourcesValidation.problems(in: sources).joined(separator: "\n")
        XCTAssertTrue(problems.contains("Unknown reader turned off: Nobody"))
        XCTAssertTrue(problems.contains(".."))
        XCTAssertTrue(problems.contains("Bad working hours from time"))
        XCTAssertTrue(problems.contains("Bad working hours to time"))
        XCTAssertTrue(problems.contains("no days"))
        XCTAssertTrue(problems.contains("Duplicate source name: Calls"))
        XCTAssertTrue(problems.contains("has no path"))
        XCTAssertTrue(problems.contains("empty heading"))
        XCTAssertFalse(problems.contains("exists on this Mac"))

        let warnings = SourcesValidation.warnings(in: sources, home: home)
        XCTAssertTrue(warnings.contains { $0.contains("Docs") && $0.contains("does not exist") })
        XCTAssertFalse(warnings.contains { $0.contains("Calls") })
    }

    func testProjectMatcherUsesConfiguredCodeFolders() {
        let fakeHome = URL(fileURLWithPath: "/Users/example")
        let matcher = ProjectMatcher([ProjectDefinition(name: "Paper", patterns: ["paper"])],
                                     codeFolders: ["~/git", "~/work/Code"], home: fakeHome)
        let homePath = fakeHome.path
        XCTAssertEqual(matcher.project(forFolder: "\(homePath)/git/demo/app"), "repo:demo")
        XCTAssertEqual(matcher.project(forFolder: "\(homePath)/work/Code/tool/src"), "repo:tool")
        XCTAssertNil(matcher.project(forFolder: "\(homePath)/elsewhere/demo"))
        XCTAssertEqual(matcher.project(forFolder: "\(homePath)/git/paper/app"), "Paper")

        let withoutHome = ProjectMatcher([], codeFolders: ["~/git", "~/git/personal"])
        XCTAssertEqual(withoutHome.project(forFolder: "/Users/x/git/personal/www.example"), "repo:www.example")
        XCTAssertEqual(withoutHome.project(forFolder: "/Users/x/git/plain"), "repo:plain")
    }
}
