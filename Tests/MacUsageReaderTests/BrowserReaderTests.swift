import SQLite3
import Foundation
import Testing
import HoursCore
@testable import MacUsageReader

@Suite(.serialized)
final class BrowserReaderTests: MacUsageTestCase {
    @Test func testReadsEveryChromiumProfileAndSafariWithMatchingRules() throws {
        let fixture = try makeFixture()
        // Chrome Default: one URL match, one title match, two repeats within a minute, one malformed title.
        try fixture.writeChromiumHistory(relativeFolder: "Google/Chrome/Default", visits: [
            ("https://alpha.example/docs?token=beta-project#gamma.example", "Notes", at(9)),
            ("https://other.example/page?q=alpha.example", "Misc", at(9.1)),
            ("https://other.example/page2#alpha.example", "Misc", at(9.2)),
            ("https://blog.example/post", "beta-project status", at(9.3)),
            ("https://blog.example/post", "beta-project status again", at(9.3 + 30.0 / 3600)),
            ("https://blog.example/post", "beta-project status later", at(9.3 + 90.0 / 3600)),
            ("https://gamma.example/" + String(repeating: "x", count: 100),
             String(repeating: "Long title ", count: 12), at(9.6)),
        ])
        // Chrome second profile.
        try fixture.writeChromiumHistory(relativeFolder: "Google/Chrome/Profile 1", visits: [
            ("https://alpha.example/other", "Profile one", at(10)),
        ])
        // Edge, Brave and Arc paths.
        try fixture.writeChromiumHistory(relativeFolder: "\u{004D}icrosoft Edge/Default", visits: [
            ("https://alpha.example/edge", "Edge page", at(10.1)),
        ])
        try fixture.writeChromiumHistory(relativeFolder: "BraveSoftware/Brave-Browser/Default", visits: [
            ("https://alpha.example/brave", "Brave page", at(10.2)),
        ])
        try fixture.writeChromiumHistory(relativeFolder: "Arc/User Data/Default", visits: [
            ("https://alpha.example/arc", "Arc page", at(10.3)),
        ])
        // Safari, whose times are seconds since 2001.
        try fixture.writeSafariHistory(visits: [
            ("https://alpha.example/safari", "Safari page", at(10.4)),
            ("https://unknown.example/", "Nothing here", at(10.5)),
        ])

        let result = try BrowserReader().read(DateInterval(start: at(8), end: at(12)),
                                              context: testContext(home: fixture.home))

        #expect(result.warnings == [])
        #expect(result.evidence.allSatisfy { $0.kind == .webVisit })
        #expect(result.evidence.allSatisfy { $0.project != nil })
        #expect(result.evidence.allSatisfy { $0.machine == "test-mac" })

        let alphaURLs = Set(result.evidence.compactMap(\.localDetail))
        #expect(alphaURLs.contains("Notes"))
        #expect(alphaURLs.contains("Profile one"))
        #expect(alphaURLs.contains("Edge page"))
        #expect(alphaURLs.contains("Brave page"))
        #expect(alphaURLs.contains("Arc page"))
        #expect(alphaURLs.contains("Safari page"))
        // Query and fragment must not be searched for project patterns.
        #expect(!(alphaURLs.contains("Misc")))

        let beta = result.evidence.filter { $0.project == "Beta" }
        #expect(beta.count == 2)
        #expect(beta[0].localDetail == "beta-project status")
        #expect(beta[1].localDetail == "beta-project status later")
        #expect(result.evidence.contains { $0.localDetail == "beta-project status" })
        #expect(beta.map(\.id).count == Set(beta.map(\.id)).count)

        // The long title is truncated to 80 characters.
        let long = try #require(result.evidence.first { $0.project == "Gamma" })
        #expect(long.localDetail?.count == 80)
        #expect(long.localDetail == String(String(repeating: "Long title ", count: 12).prefix(80)))

        // Total includes unmatched visits; matched count counts returned evidence.
        #expect(result.note.contains("\(result.evidence.count) of 13 visits matched a project"))
    }

    @Test func testCollapsesSameURLWithinAMinuteAcrossBrowsers() throws {
        let fixture = try makeFixture()
        try fixture.writeChromiumHistory(relativeFolder: "Google/Chrome/Default", visits: [
            ("https://alpha.example/shared", "Chrome visit", at(9)),
            ("https://alpha.example/shared", "Chrome repeat", at(9.0 + 30.0 / 3600)),
        ])
        try fixture.writeSafariHistory(visits: [
            ("https://alpha.example/shared", "Safari visit", at(9.0 + 15.0 / 3600)),
            ("https://alpha.example/shared", "Safari later", at(9.0 + 120.0 / 3600)),
        ])
        let result = try BrowserReader().read(DateInterval(start: at(8), end: at(10)),
                                              context: testContext(home: fixture.home))
        #expect(result.evidence.count == 2)
        #expect(result.evidence.map(\.localDetail) == ["Chrome visit", "Safari later"])
    }

    @Test func testIntervalEdgesAreHalfOpen() throws {
        let fixture = try makeFixture()
        try fixture.writeChromiumHistory(relativeFolder: "Google/Chrome/Default", visits: [
            ("https://alpha.example/start", "At start", at(9)),
            ("https://alpha.example/end", "At end", at(10)),
            ("https://alpha.example/middle", "Inside", at(9.5)),
        ])
        let result = try BrowserReader().read(DateInterval(start: at(9), end: at(10)),
                                              context: testContext(home: fixture.home))
        #expect(Set(result.evidence.compactMap(\.localDetail)) == ["At start", "Inside"])
    }

    @Test func testOneUnreadableBrowserDoesNotLoseTheOthers() throws {
        let fixture = try makeFixture()
        try fixture.writeChromiumHistory(relativeFolder: "Google/Chrome/Default", visits: [
            ("https://alpha.example/good", "Good page", at(9)),
        ])
        // A corrupt file where Brave's History would be.
        let corrupt = fixture.home.appendingPathComponent(
            "Library/Application Support/BraveSoftware/Brave-Browser/Default/History")
        try FileManager.default.createDirectory(at: corrupt.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not a sqlite database".utf8).write(to: corrupt)
        try fixture.writeSafariHistory(visits: [
            ("https://alpha.example/safari", "Safari page", at(9.1)),
        ])

        let result = try BrowserReader().read(DateInterval(start: at(8), end: at(10)),
                                              context: testContext(home: fixture.home))
        #expect(Set(result.evidence.compactMap(\.localDetail)) == ["Good page", "Safari page"])
        #expect(!(result.warnings.isEmpty))
        #expect(!(result.warnings.contains { $0.contains("Good page") || $0.contains("alpha.example") }))
    }

    @Test func testMissingTablesInOneBrowserIsAWarningAndTheRestSurvive() throws {
        let fixture = try makeFixture()
        try fixture.writeChromiumHistory(relativeFolder: "Google/Chrome/Default", visits: [
            ("https://alpha.example/good", "Good page", at(9)),
        ])
        let emptyDB = fixture.home.appendingPathComponent("Library/Application Support/\u{004D}icrosoft Edge/Default/History")
        try FileManager.default.createDirectory(at: emptyDB.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        runSQLiteOpen(&db, emptyDB)
        if let db {
            sqlite3_exec(db, "CREATE TABLE nothing (id INTEGER PRIMARY KEY);", nil, nil, nil)
            sqlite3_close(db)
        }
        let result = try BrowserReader().read(DateInterval(start: at(8), end: at(10)),
                                              context: testContext(home: fixture.home))
        #expect(result.evidence.map(\.localDetail) == ["Good page"])
        #expect(result.warnings.count == 1)
    }

    @Test func testRefusedHistoryThrowsNeedsFullDiskAccess() throws {
        let fixture = try makeFixture()
        let history = try fixture.writeChromiumHistory(relativeFolder: "Google/Chrome/Default", visits: [
            ("https://alpha.example/good", "Good page", at(9)),
        ])
        try fixture.setPermissions(0o000, at: history)
        defer { try? fixture.setPermissions(0o644, at: history) }
                let thrownError = #expect(throws: (any Error).self) { try BrowserReader().read(DateInterval(start: at(8), end: at(10)),
                                                       context: testContext(home: fixture.home)) }
        if let error = thrownError {
            guard case ReaderError.needsFullDiskAccess = error else {
                Issue.record("expected needsFullDiskAccess, got \(error)")
                return
            }
        
        } else {
            Issue.record("expected an error to be thrown")
        }
    }

    @Test func testMissingBrowsersAreSkipped() throws {
        let fixture = try makeFixture()
        let result = try BrowserReader().read(DateInterval(start: at(8), end: at(10)),
                                              context: testContext(home: fixture.home))
        #expect(result.evidence.isEmpty)
        #expect(result.warnings.isEmpty)
        #expect(result.note == "0 of 0 visits matched a project")
    }

    @Test func testOneRefusedBrowserWarnsWhileAnotherIsStillRead() throws {
        let fixture = try makeFixture()
        let history = try fixture.writeChromiumHistory(relativeFolder: "Google/Chrome/Default", visits: [
            ("https://alpha.example/chrome", "Chrome page", at(9)),
        ])
        try fixture.writeSafariHistory(visits: [
            ("https://alpha.example/safari", "Safari page", at(9.1)),
        ])
        try fixture.setPermissions(0o000, at: history)
        defer { try? fixture.setPermissions(0o644, at: history) }
        let result = try BrowserReader().read(DateInterval(start: at(8), end: at(10)),
                                              context: testContext(home: fixture.home))
        #expect(result.evidence.map(\.localDetail) == ["Safari page"])
        #expect(result.warnings.contains { $0.contains("Chrome") && $0.localizedCaseInsensitiveContains("Full Disk Access") })
        #expect(!(result.warnings.contains { $0.contains("Safari page") || $0.contains("alpha.example") }))
    }
}

private func runSQLiteOpen(_ db: inout OpaquePointer?, _ url: URL) {
    sqlite3_open(url.path, &db)
}
