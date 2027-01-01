import Foundation
import Testing
@testable import MacUsageReader

@Suite(.serialized)
final class FullDiskAccessTests: MacUsageTestCase {
    @Test func testSettingsURLPointsAtTheFullDiskAccessPane() {
        let url = FullDiskAccess.settingsURL
        #expect(url.scheme == "x-apple.systempreferences")
        #expect(url.absoluteString.contains("Privacy_AllFiles"))
    }

    @Test func testReadableProtectedFileIsGranted() throws {
        let fixture = try makeFixture()
        let history = fixture.home.appendingPathComponent("Library/Safari/History.db")
        try FileManager.default.createDirectory(at: history.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: history)
        #expect(FullDiskAccess.isGranted(home: fixture.home))
    }

    @Test func testRefusedProtectedFileIsNotGranted() throws {
        let fixture = try makeFixture()
        let history = fixture.home.appendingPathComponent("Library/Safari/History.db")
        try FileManager.default.createDirectory(at: history.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: history)
        try fixture.setPermissions(0o000, at: history)
        defer { try? fixture.setPermissions(0o644, at: history) }
        #expect(!(FullDiskAccess.isGranted(home: fixture.home)))
    }

    @Test func testKnowledgeDatabaseIsAlsoChecked() throws {
        let fixture = try makeFixture()
        let db = fixture.home.appendingPathComponent("Library/Application Support/Knowledge/knowledgeC.db")
        try FileManager.default.createDirectory(at: db.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: db)
        #expect(FullDiskAccess.isGranted(home: fixture.home))
        try fixture.setPermissions(0o000, at: db)
        defer { try? fixture.setPermissions(0o644, at: db) }
        #expect(!(FullDiskAccess.isGranted(home: fixture.home)))
    }

    @Test func testAnEmptyHomeIsNotGranted() throws {
        let fixture = try makeFixture()
        #expect(!(FullDiskAccess.isGranted(home: fixture.home)))
    }
}
