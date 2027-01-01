import Foundation
import Testing
@testable import HoursCore

final class SourcesTests {
    private var home: URL!

    init() throws {

        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("SourcesTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    }

    deinit {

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

    @Test func testPatternMatchesSpacesDotsSeveralStarsProjectAndDate() throws {
        try write("Notes/Bluebird/calls/2026-12-03 call notes.final.md")
        try write("Notes/Bluebird/calls/other.md")
        try write("Notes/Bluebird/calls/2026-12-04.md")
        try write("Notes/Harbor/calls/2026-12-03.md")

        let pattern = PathPattern("~/Notes/{project}/calls/{date} *.*.md")
        let matches = pattern.matchFiles(in: home)
        #expect(matches.count == 1)
        #expect(matches.first?.projectFolder == "Bluebird")
        #expect(matches.first?.date == "2026-12-03")
        #expect(matches.first?.relativePath == "Bluebird/calls/2026-12-03 call notes.final.md")
        #expect(matches.first?.projectText == "Notes/Bluebird/")

        let stars = PathPattern("~/Notes/{project}/calls/*.*.md").matchFiles(in: home)
        #expect(stars.map(\.url.lastPathComponent) == ["2026-12-03 call notes.final.md"])

        let twoStars = PathPattern("~/Notes/*/*/*.md").matchFiles(in: home)
        #expect(twoStars.count == 4)
    }

    @Test func testPatternRejectsParentTraversalAndBadPlaceholders() {
        #expect(PathPattern.problem(in: "") != nil)
        #expect(PathPattern.problem(in: "Notes/x") != nil)
        #expect(PathPattern.problem(in: "~/Notes/../secret/*.md") != nil)
        #expect(PathPattern.problem(in: "~/Notes/{client}/*.md") != nil)
        #expect(PathPattern.problem(in: "~/Notes/{project/*.md") != nil)
        #expect(PathPattern.problem(in: "~/Notes/project}/*.md") != nil)
        #expect(PathPattern.problem(in: "~/Notes/{project}/calls/{date}.md") == nil)
        #expect(PathPattern("~/Notes/../secret/*.md").matchFiles(in: home).count == 0)
    }

    @Test func testPatternDoesNotFollowSymbolicLinksOrMatchHiddenEntries() throws {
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
        #expect(matches.map(\.url.lastPathComponent) == ["note.md"])
        #expect(matches.map(\.projectFolder) == ["Real"])
    }

    @Test func testPatternStaysInsideHomeFolder() throws {
        try write("Notes/Inside/a.md")
        let sibling = home.deletingLastPathComponent()
            .appendingPathComponent("SourcesTestsSibling-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: sibling, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sibling) }
        try Data("x".utf8).write(to: sibling.appendingPathComponent("a.md"))
        let matches = PathPattern("~/Notes/*/a.md").matchFiles(in: home)
        #expect(matches.map(\.url.lastPathComponent) == ["a.md"])
        #expect(matches.map(\.relativePath) == ["Inside/a.md"])
    }

    @Test func testPatternMatchesFoldersWithWildcardForDocuments() throws {
        try write("Library/CloudStorage/OneDrive-Contoso/plan.md")
        try write("Library/CloudStorage/OneDrive - Other/plan.md")
        try write("Library/CloudStorage/NotOneDrive/plan.md")
        let matches = PathPattern("~/Library/CloudStorage/OneDrive*").matchDirectories(in: home)
        #expect(Set(matches.map(\.url.lastPathComponent)) == ["OneDrive-Contoso", "OneDrive - Other"])
    }

    @Test func testAnotherDriveWorksButLinksOutsideHomeAreNotFollowed() throws {
        // The real path, because the temporary folder itself is reached through a link.
        let real = try #require(realpath(FileManager.default.temporaryDirectory.path, nil).map { pointer -> String in
            defer { free(pointer) }
            return String(cString: pointer)
        })
        let drive = URL(fileURLWithPath: real).appendingPathComponent("SourcesTestsDrive-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: drive) }
        try FileManager.default.createDirectory(at: drive.appending(path: "Notes"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: drive.appending(path: "Notes/a.md"))
        try FileManager.default.createSymbolicLink(at: drive.appending(path: "Link"),
                                                   withDestinationURL: drive.appending(path: "Notes"))
        #expect(PathPattern(drive.path + "/Notes/*.md").matchFiles(in: home).count == 1)
        #expect(PathPattern(drive.path + "/Link/*.md").matchFiles(in: home).count == 0)
    }

    // MARK: - Configuration

    @Test func testDecodeDefaultsAndUnknownKeys() throws {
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
        let sources = try #require(setup.sources)
        #expect(sources.transcriptList.first?.dateField == "date")
        #expect(sources.transcriptList.first?.idField == "granola_id")
        #expect(sources.timelineList.first?.counts == .attended)
        #expect(sources.timelineList.first?.projectFields == TimelineSource.defaultProjectFields)
        #expect(sources.documentList.first?.types == DocumentSource.defaultTypes)
        #expect(sources.documentList.first?.sharedFolders == [])
        #expect(sources.workdayValue == Workday.default)
        #expect(sources.codeFolderList == SourcesConfig.defaultCodeFolders)
        #expect(sources.offList.isEmpty)
    }

    @Test func testMergeReplacesOnlyPresentParts() {
        let current = SourcesConfig(off: ["Copilot"], codeFolders: ["~/code"], workday: Workday(),
                                    transcripts: [TranscriptSource(name: "Calls", path: "~/a/*.md")],
                                    timelines: [TimelineSource(name: "Journal", path: "~/j/{date}.md",
                                                               heading: "Timeline")])
        let incoming = SourcesConfig(workday: Workday(days: [.mon], from: "09:00", to: "17:00"),
                                     documents: [DocumentSource(name: "Docs", path: "~/Documents")])
        let merged = current.merging(incoming)
        #expect(merged.off == ["Copilot"])
        #expect(merged.codeFolders == ["~/code"])
        #expect(merged.transcriptList.map(\.name) == ["Calls"])
        #expect(merged.timelineList.map(\.name) == ["Journal"])
        #expect(merged.documentList.map(\.name) == ["Docs"])
        #expect(merged.workday?.from == "09:00")
        #expect(merged.perMac.workday == nil)
    }

    @Test func testWorkdayDefaultsAndPartialDecode() throws {
        let decoded = try JSONDecoder().decode(Workday.self, from: Data(#"{"from":"09:00"}"#.utf8))
        #expect(decoded.days == Weekday.workdays)
        #expect(decoded.from == "09:00")
        #expect(decoded.to == "18:00")
        let data = try SetupFile(version: 1, sources: SourcesConfig(
            workday: Workday(days: [.mon, .tue], from: "07:30", to: "16:00")
        )).encode()
        let round = try SetupFile.decode(data)
        #expect(round.sources?.workday == Workday(days: [.mon, .tue], from: "07:30", to: "16:00"))
    }

    @Test func testValidationListsProblemsAndMissingFoldersAreWarnings() throws {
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
        #expect(problems.contains("Unknown reader turned off: Nobody"))
        #expect(problems.contains(".."))
        #expect(problems.contains("Bad working hours from time"))
        #expect(problems.contains("Bad working hours to time"))
        #expect(problems.contains("no days"))
        #expect(problems.contains("Duplicate source name: Calls"))
        #expect(problems.contains("has no path"))
        #expect(problems.contains("empty heading"))
        #expect(!(problems.contains("exists on this Mac")))

        let warnings = SourcesValidation.warnings(in: sources, home: home)
        #expect(warnings.contains { $0.contains("Docs") && $0.contains("does not exist") })
        #expect(!(warnings.contains { $0.contains("Calls") }))
    }

    @Test func testProjectMatcherUsesConfiguredCodeFolders() {
        let fakeHome = URL(fileURLWithPath: "/Users/example")
        let matcher = ProjectMatcher([ProjectDefinition(name: "Paper", patterns: ["paper"])],
                                     codeFolders: ["~/git", "~/work/Code"], home: fakeHome)
        let homePath = fakeHome.path
        #expect(matcher.project(forFolder: "\(homePath)/git/demo/app") == "repo:demo")
        #expect(matcher.project(forFolder: "\(homePath)/work/Code/tool/src") == "repo:tool")
        #expect(matcher.project(forFolder: "\(homePath)/elsewhere/demo") == nil)
        #expect(matcher.project(forFolder: "\(homePath)/git/paper/app") == "Paper")

        let withoutHome = ProjectMatcher([], codeFolders: ["~/git", "~/git/personal"])
        #expect(withoutHome.project(forFolder: "/Users/x/git/personal/www.example") == "repo:www.example")
        #expect(withoutHome.project(forFolder: "/Users/x/git/plain") == "repo:plain")
    }
}
