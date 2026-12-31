import Darwin
import Foundation
import HoursCore
import Testing
@testable import FilesReader

final class FilesReaderTests {
    private let start = Date(timeIntervalSince1970: 1_790_000_000)
    private var end: Date { start.addingTimeInterval(3600) }
    private var home: URL!
    private var oneDrive: URL!

    init() throws {

        home = FileManager.default.temporaryDirectory.appending(path: "FilesReaderTests-\(UUID().uuidString)")
        oneDrive = home.appending(path: "Library/CloudStorage/OneDrive-Contoso")
        try FileManager.default.createDirectory(at: oneDrive, withIntermediateDirectories: true)
    }

    deinit {

        if let home { try? FileManager.default.removeItem(at: home) }
    }

    @Test func testProjectInADocumentPathNamesTheProject() throws {
        for client in ["Lark", "Other Client"] {
            try addFile("Work/\(client)/plan.md", modified: start.addingTimeInterval(60))
        }
        let source = DocumentSource(name: "Documents", path: "~/Library/CloudStorage/OneDrive-Contoso/Work/{project}")
        let context = ReaderContext(home: home, machine: "TestMac",
                                    matcher: ProjectMatcher([ProjectDefinition(name: "LARK", patterns: ["lark"])]),
                                    me: ["Rivera"])
        let result = try DocumentReader(source: source).read(DateInterval(start: start, end: end), context: context)
        #expect(Set(result.evidence.compactMap(\.project)) == ["LARK", "Other Client"])
        #expect(Set(result.evidence.map(\.id)).count == 2)
        #expect(result.stats?.timedEntries == 2)
    }

    // MARK: - Helpers

    private func url(_ relative: String) -> URL {
        oneDrive.appending(path: relative)
    }

    private func makeParent(_ target: URL) throws {
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
    }

    @discardableResult
    private func addFile(_ relative: String, modified: Date, contents: String = "hello") throws -> URL {
        let target = url(relative)
        try makeParent(target)
        try Data(contents.utf8).write(to: target)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: target.path)
        return target
    }

    private func setExactTime(_ target: URL, seconds: Int, nanoseconds: Int = 0) {
        var times = [
            timespec(tv_sec: seconds, tv_nsec: nanoseconds),
            timespec(tv_sec: seconds, tv_nsec: nanoseconds),
        ]
        #expect(utimensat(AT_FDCWD, target.path, &times, 0) == 0)
    }

    private func coreXML(_ author: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <cp:coreProperties xmlns:cp="http://schemas.openxmlformats.org/package/2006/metadata/core-properties">\
        <cp:lastModifiedBy>\(author)</cp:lastModifiedBy></cp:coreProperties>
        """
    }

    private func addOffice(_ relative: String, modified: Date, entries: [String: String]) throws -> URL {
        let target = url(relative)
        try makeParent(target)
        let staging = home.appending(path: "staging-\(UUID().uuidString)")
        let archive = home.appending(path: "archive-\(UUID().uuidString).zip")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: staging)
            try? FileManager.default.removeItem(at: archive)
        }
        for (name, content) in entries {
            let file = staging.appending(path: name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try Data(content.utf8).write(to: file)
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = staging
        process.arguments = ["-q", "-X", archive.path] + entries.keys.sorted()
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0, "zip failed")
        try Data(contentsOf: archive).write(to: target)
        try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: target.path)
        return target
    }

    private func addOffice(_ relative: String, modified: Date, author: String) throws -> URL {
        try addOffice(relative, modified: modified, entries: ["docProps/core.xml": coreXML(author)])
    }

    private func addMissingCoreOffice(_ relative: String, modified: Date) throws -> URL {
        try addOffice(relative, modified: modified, entries: ["word/document.xml": "<xml/>"])
    }

    private var oldDocumentSource: DocumentSource {
        DocumentSource(
            name: "Files", path: "~/Library/CloudStorage/OneDrive*",
            types: ["docx", "xlsx", "xlsm", "pptx", "md", "html", "pdf", "vsdx", "drawio"],
            skipFolders: ["node_modules", ".git", ".obsidian", ".smart-env", "tools", "recordings", "1-personal", "calls"],
            sharedFolders: ["Shortcuts"]
        )
    }

    private func context(me: [String] = ["Rivera"], machine: String = "TestMac",
                         matcher: ProjectMatcher = ProjectMatcher(),
                         sources: SourcesConfig? = nil) -> ReaderContext {
        let config = sources ?? SourcesConfig(documents: [oldDocumentSource])
        return ReaderContext(home: home, machine: machine, matcher: matcher, me: me, sources: config)
    }

    private func read(_ context: ReaderContext? = nil) throws -> ReaderResult {
        try DocumentReader(source: oldDocumentSource).read(DateInterval(start: start, end: end),
                                                           context: context ?? self.context())
    }

    // MARK: - Tests

    @Test func testSkipsExcludedFoldersLockFilesAndOtherExtensions() throws {
        try addFile("Keep/note.md", modified: start.addingTimeInterval(60))
        for folder in ["node_modules", ".git", ".obsidian", ".smart-env", "tools", "Recordings",
                       "1-Personal", "calls"] {
            try addFile("\(folder)/draft.md", modified: start.addingTimeInterval(60))
        }
        try addFile("Keep/calls/transcript.md", modified: start.addingTimeInterval(60))
        try addFile("Keep/tools/readme.md", modified: start.addingTimeInterval(60))
        try addFile("~$Budget.docx", modified: start.addingTimeInterval(60), contents: "lock")
        try addFile("~$Note.md", modified: start.addingTimeInterval(60))
        try addFile("Keep/notes.txt", modified: start.addingTimeInterval(60))
        try addFile("Keep/image.png", modified: start.addingTimeInterval(60))
        try addFile("Keep/data.csv", modified: start.addingTimeInterval(60))

        let result = try read()
        #expect(result.evidence.count == 1)
        #expect(result.evidence.first?.localDetail == "note.md")
        #expect(result.note == "1 files; 0 last edited by teammates and left out")
        #expect(result.warnings.isEmpty)
    }

    @Test func testSupportedExtensionsAreReadCaseInsensitively() throws {
        let when = start.addingTimeInterval(120)
        for ext in ["docx", "xlsx", "xlsm", "pptx"] {
            _ = try addOffice("Files/office.\(ext)", modified: when, author: "Rivera")
        }
        for ext in ["md", "html", "pdf", "vsdx", "drawio"] {
            try addFile("Files/plain.\(ext)", modified: when)
        }
        try addFile("Files/UPPER.MD", modified: when)
        _ = try addOffice("Files/Deck.PPTX", modified: when, author: "Rivera")
        try addFile("Files/ignored.docx.txt", modified: when)

        let result = try read()
        #expect(result.evidence.count == 11)
        #expect(result.evidence.allSatisfy { $0.kind == .fileEdit })
    }

    @Test func testIntervalEdges() throws {
        let cases: [(String, Date)] = [
            ("before.md", start.addingTimeInterval(-1)),
            ("at-start.md", start),
            ("inside.md", start.addingTimeInterval(1)),
            ("at-end.md", end),
            ("after.md", end.addingTimeInterval(1)),
        ]
        for (name, date) in cases {
            try addFile(name, modified: date)
        }

        let result = try read()
        let names = Set(result.evidence.compactMap(\.localDetail))
        #expect(names == ["at-start.md", "inside.md", "at-end.md"])
    }

    @Test func testOfficeMetadataClassifiesAuthor() throws {
        let when = start.addingTimeInterval(60)
        _ = try addOffice("Office/me.docx", modified: when, author: "Rivera")
        _ = try addOffice("Office/email.xlsx", modified: when, author: "Sam Rivera <sam@example.com>")
        _ = try addOffice("Office/other.pptx", modified: when, author: "Jane Doe")
        _ = try addOffice("Office/blank.xlsm", modified: when, author: "")
        _ = try addOffice("Office/unnamed.docx", modified: when, author: "Un-named")
        _ = try addOffice("Office/python.docx", modified: when, author: "python-docx")
        _ = try addOffice("Office/pythonCase.pptx", modified: when, author: "Python-Docx")
        _ = try addMissingCoreOffice("Office/no-core.docx", modified: when)
        _ = try addOffice("Office/no-tag.docx", modified: when,
                          entries: ["docProps/core.xml": "<cp:coreProperties><dc:title>x</dc:title></cp:coreProperties>"])
        _ = try addOffice("Office/self-closing.docx", modified: when,
                          entries: ["docProps/core.xml": "<cp:coreProperties><cp:lastModifiedBy/></cp:coreProperties>"])
        try addFile("Office/broken.docx", modified: when, contents: "not a zip archive")

        let result = try read()
        let byName = Dictionary(uniqueKeysWithValues: result.evidence.compactMap { evidence in
            evidence.localDetail.map { ($0, evidence) }
        })
        #expect(byName["me.docx"]?.kind == .fileEdit)
        #expect(byName["email.xlsx"]?.kind == .fileEdit)
        #expect(byName["other.pptx"] == nil)
        #expect(byName["blank.xlsm"]?.kind == .fileShared)
        #expect(byName["unnamed.docx"]?.kind == .fileShared)
        #expect(byName["python.docx"]?.kind == .fileShared)
        #expect(byName["pythonCase.pptx"]?.kind == .fileShared)
        #expect(byName["no-core.docx"]?.kind == .fileShared)
        #expect(byName["no-tag.docx"]?.kind == .fileShared)
        #expect(byName["self-closing.docx"]?.kind == .fileShared)
        #expect(byName["broken.docx"]?.kind == .fileShared)
        #expect(result.evidence.count == 10)
        #expect(result.note == "10 files; 1 last edited by teammates and left out")
    }

    @Test func testOfficePathsWithUnzipWildcardCharacters() throws {
        let when = start.addingTimeInterval(60)
        _ = try addOffice("Reports/Report [Final].docx", modified: when, author: "Rivera")
        _ = try addOffice("Reports/a*b.xlsx", modified: when, author: "Rivera")
        _ = try addOffice("Reports/quest?ion.pptx", modified: when, author: "Rivera")

        let result = try read()
        #expect(result.evidence.count == 3)
        #expect(result.evidence.allSatisfy { $0.kind == .fileEdit })
    }

    @Test func testShortcutsFilesAreSharedExceptOfficeMetadata() throws {
        let when = start.addingTimeInterval(60)
        try addFile("Shortcuts/Shared.md", modified: when)
        try addFile("Team/Shortcuts/Nested.md", modified: when)
        try addFile("Team/NotShortcuts/Normal.md", modified: when)
        _ = try addOffice("Shortcuts/mine.docx", modified: when, author: "Rivera")
        _ = try addOffice("Shortcuts/theirs.docx", modified: when, author: "Jane Doe")
        _ = try addOffice("Shortcuts/unknown.docx", modified: when, author: "")

        let result = try read()
        let byName = Dictionary(uniqueKeysWithValues: result.evidence.compactMap { evidence in
            evidence.localDetail.map { ($0, evidence) }
        })
        #expect(byName["Shared.md"]?.kind == .fileShared)
        #expect(byName["Nested.md"]?.kind == .fileShared)
        #expect(byName["Normal.md"]?.kind == .fileEdit)
        #expect(byName["mine.docx"]?.kind == .fileEdit)
        #expect(byName["theirs.docx"] == nil)
        #expect(byName["unknown.docx"]?.kind == .fileShared)
        #expect(result.note == "5 files; 1 last edited by teammates and left out")
    }

    @Test func testProjectIDAndLocalDetail() throws {
        let when = start.addingTimeInterval(180)
        let seconds = Int(when.timeIntervalSince1970)
        try addFile("TeamProj/plan.md", modified: when)
        try addFile("Other/file.md", modified: when)
        let matcher = ProjectMatcher([
            ProjectDefinition(name: "TeamProj", patterns: ["^/TeamProj/"]),
            ProjectDefinition(name: "WrongRoot", patterns: ["OneDrive-Contoso"]),
        ])
        let ctx = context(machine: "MacA", matcher: matcher)

        let first = try read(ctx)
        let plan = try #require(first.evidence.first { $0.localDetail == "plan.md" })
        let other = try #require(first.evidence.first { $0.localDetail == "file.md" })
        #expect(plan.project == "TeamProj")
        #expect(other.project == nil)
        #expect(plan.id == Evidence.id(.fileEdit, "/TeamProj/plan.md", "\(seconds)"))
        #expect(plan.localDetail == "plan.md")
        #expect(plan.start == when)

        let second = try read(context(machine: "MacB", matcher: matcher))
        let planOnB = try #require(second.evidence.first { $0.localDetail == "plan.md" })
        #expect(planOnB.id == plan.id)
        #expect(planOnB.machine == "MacB")
    }

    @Test func testIDUsesWholeSeconds() throws {
        let file = url("Fraction/doc.md")
        try makeParent(file)
        try Data("x".utf8).write(to: file)
        let seconds = Int(start.timeIntervalSince1970) + 100
        setExactTime(file, seconds: seconds, nanoseconds: 900_000_000)

        let result = try read()
        let evidence = try #require(result.evidence.first)
        #expect(evidence.id == Evidence.id(.fileEdit, "/Fraction/doc.md", "\(seconds)"))
        #expect(abs(evidence.start.timeIntervalSince1970 - (Double(seconds) + 0.9)) <= 0.0001)
    }

    @Test func testSymbolicLinksAreNotFollowed() throws {
        let outside = home.appending(path: "outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try Data("secret".utf8).write(to: outside.appending(path: "secret.md"))
        try Data("linked".utf8).write(to: home.appending(path: "target.md"))
        try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(60)],
                                              ofItemAtPath: outside.appending(path: "secret.md").path)
        try FileManager.default.setAttributes([.modificationDate: start.addingTimeInterval(60)],
                                              ofItemAtPath: home.appending(path: "target.md").path)

        try addFile("Real/note.md", modified: start.addingTimeInterval(60))
        let fileLink = url("Real/linked.md")
        try FileManager.default.createSymbolicLink(at: fileLink, withDestinationURL: home.appending(path: "target.md"))
        let dirLink = url("LinkedFolder")
        try FileManager.default.createSymbolicLink(at: dirLink, withDestinationURL: outside)

        let result = try read()
        #expect(result.evidence.map(\.localDetail) == ["note.md"])
    }

    @Test func testDatalessOfficeFilesAreSharedAndNotOpened() {
        let isMe: (String) -> Bool = { $0.localizedCaseInsensitiveContains("Rivera") }
        #expect(DocumentReader.isDataless(UInt32(SF_DATALESS)))
        #expect(DocumentReader.isDataless(UInt32(SF_DATALESS) | 1))
        #expect(!(DocumentReader.isDataless(0)))
        #expect(!(DocumentReader.isDataless(1)))
        #expect(DocumentReader.decide(isOffice: true, inSharedFolder: false, isDataless: true,
                                          author: "Rivera", isMe: isMe) == .shared)
        #expect(DocumentReader.decide(isOffice: false, inSharedFolder: false, isDataless: true,
                                          author: nil, isMe: isMe) == .edit)
        #expect(DocumentReader.decide(isOffice: true, inSharedFolder: true, isDataless: false,
                                          author: "Rivera", isMe: isMe) == .edit)
    }

    @Test func testUnreadableFolderWarnsAndKeepsOtherFiles() throws {
        if getuid() == 0 { try Test.cancel("permissions do not restrict root") }
        try addFile("Good/a.md", modified: start.addingTimeInterval(60))
        try addFile("Bad/b.md", modified: start.addingTimeInterval(60))
        let bad = url("Bad")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: bad.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bad.path)
        }

        let result = try read()
        #expect(result.evidence.map(\.localDetail) == ["a.md"])
        #expect(!(result.warnings.isEmpty))
        #expect(!(result.warnings.contains { $0.contains("Bad") || $0.contains("b.md") }))
    }

    @Test func testEmptyMeSkipsOfficeEditsAndWarns() throws {
        let when = start.addingTimeInterval(60)
        _ = try addOffice("Office/mine.docx", modified: when, author: "Rivera")
        try addFile("Keep/note.md", modified: when)
        let result = try read(context(me: []))
        #expect(result.warnings.contains("Add your name in Settings so your commits count"))
        #expect(result.evidence.first { $0.localDetail == "mine.docx" } == nil)
        #expect(result.evidence.first { $0.localDetail == "note.md" } != nil)
    }

    @Test func testNoOneDriveReturnsEmptyResult() throws {
        let bareHome = FileManager.default.temporaryDirectory
            .appending(path: "FilesReaderBare-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: bareHome, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bareHome) }
        let other = bareHome.appending(path: "Library/CloudStorage/OneDrive-Personal")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try Data("x".utf8).write(to: other.appending(path: "note.md"))

        let result = try DocumentReader(source: oldDocumentSource).read(
            DateInterval(start: start, end: end),
            context: ReaderContext(home: bareHome, machine: "TestMac", me: ["Rivera"],
                                   sources: SourcesConfig(documents: [oldDocumentSource])))
        #expect(result.evidence.isEmpty)
        #expect(result.warnings.isEmpty)
        #expect(result.note == "0 files; 0 last edited by teammates and left out")
    }
}
