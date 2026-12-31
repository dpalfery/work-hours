import Foundation
import HoursCore
import XCTest
@testable import FilesReader

final class OldLayoutFilesRecordTests: XCTestCase {
    private var home: URL!
    private var oneDrive: URL!
    private let base: Int64 = 1_796_200_000

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory
            .appendingPathComponent("OldLayoutFiles-\(UUID().uuidString)", isDirectory: true)
        oneDrive = home.appending(path: "Library/CloudStorage/OneDrive-Contoso")
        try FileManager.default.createDirectory(at: oneDrive, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let home { try? FileManager.default.removeItem(at: home) }
    }

    private func addFile(_ relative: String, offset: Int64) throws {
        let url = oneDrive.appending(path: relative)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("hello".utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: TimeInterval(base + offset))],
                                              ofItemAtPath: url.path)
    }

    func testRecordOldFilesReaderOnOldLayout() throws {
        try addFile("ClientOne/plan.md", offset: 60)
        try addFile("Shortcuts/Shared.md", offset: 120)
        try addFile("1-Personal/Journal/note.md", offset: 180)
        try addFile("Notes/ClientOne/calls/transcripts/one.md", offset: 240)
        try addFile("Tools/readme.md", offset: 300)
        try addFile("Other/skip.txt", offset: 360)
        let matcher = ProjectMatcher([
            ProjectDefinition(name: "Bluebird", patterns: ["bluebird"]),
            ProjectDefinition(name: "MatchedClient", patterns: ["clientone"]),
        ])
        let context = ReaderContext(home: home, machine: "TestMac", matcher: matcher, me: ["tester"])
        let interval = DateInterval(start: Date(timeIntervalSince1970: TimeInterval(base)),
                                    end: Date(timeIntervalSince1970: TimeInterval(base + 600)))
        let source = DocumentSource(
            name: "Files", path: "~/Library/CloudStorage/OneDrive*",
            types: ["docx", "xlsx", "xlsm", "pptx", "md", "html", "pdf", "vsdx", "drawio"],
            skipFolders: ["node_modules", ".git", ".obsidian", ".smart-env", "tools", "recordings", "1-personal", "calls"],
            sharedFolders: ["Shortcuts"]
        )
        var configured = context
        configured.sources = SourcesConfig(documents: [source])
        let result = try DocumentReader(source: source).read(interval, context: configured)
        let lines = result.evidence.map { e -> String in
            let start = Int(e.start.timeIntervalSince1970)
            return "\(e.id)|\(e.kind.rawValue)|\(start)|\(start)|\(e.project ?? "-")|\(e.localDetail ?? "-")|\(e.machine)"
        }.joined(separator: "\n")
        // Recorded from the old FilesReader on this fixture before it moved to configuration.
        XCTAssertEqual(lines, """
        1c4679550257ca7435778d89571ad9cb|fileEdit|1796200060|1796200060|MatchedClient|plan.md|TestMac
        5c5bf7c5972f2bf2146b0c76a3f9be40|fileShared|1796200120|1796200120|-|Shared.md|TestMac
        """)
        XCTAssertEqual(result.note, "2 files; 0 last edited by teammates and left out")
    }
}
