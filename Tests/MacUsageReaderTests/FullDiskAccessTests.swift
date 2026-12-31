import XCTest
@testable import MacUsageReader

final class FullDiskAccessTests: MacUsageTestCase {
    func testSettingsURLPointsAtTheFullDiskAccessPane() {
        let url = FullDiskAccess.settingsURL
        XCTAssertEqual(url.scheme, "x-apple.systempreferences")
        XCTAssertTrue(url.absoluteString.contains("Privacy_AllFiles"))
    }

    func testReadableProtectedFileIsGranted() throws {
        let fixture = try makeFixture()
        let history = fixture.home.appendingPathComponent("Library/Safari/History.db")
        try FileManager.default.createDirectory(at: history.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: history)
        XCTAssertTrue(FullDiskAccess.isGranted(home: fixture.home))
    }

    func testRefusedProtectedFileIsNotGranted() throws {
        let fixture = try makeFixture()
        let history = fixture.home.appendingPathComponent("Library/Safari/History.db")
        try FileManager.default.createDirectory(at: history.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: history)
        try fixture.setPermissions(0o000, at: history)
        defer { try? fixture.setPermissions(0o644, at: history) }
        XCTAssertFalse(FullDiskAccess.isGranted(home: fixture.home))
    }

    func testKnowledgeDatabaseIsAlsoChecked() throws {
        let fixture = try makeFixture()
        let db = fixture.home.appendingPathComponent("Library/Application Support/Knowledge/knowledgeC.db")
        try FileManager.default.createDirectory(at: db.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: db)
        XCTAssertTrue(FullDiskAccess.isGranted(home: fixture.home))
        try fixture.setPermissions(0o000, at: db)
        defer { try? fixture.setPermissions(0o644, at: db) }
        XCTAssertFalse(FullDiskAccess.isGranted(home: fixture.home))
    }

    func testAnEmptyHomeIsNotGranted() throws {
        let fixture = try makeFixture()
        XCTAssertFalse(FullDiskAccess.isGranted(home: fixture.home))
    }
}
