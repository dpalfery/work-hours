import AppUsage
import Foundation
import HoursCore
import SQLite3
import XCTest
@testable import MacUsageReader

/// A UTC calendar so day boundaries do not depend on the Mac running the tests.
let utcCalendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()

/// 2026-10-01 00:00 UTC.
let dayOne = Date(timeIntervalSince1970: 1_790_812_800)

/// A moment on a day starting at `dayOne`.
func at(_ hour: Double, day: Int = 0) -> Date {
    dayOne.addingTimeInterval(Double(day) * 86_400 + hour * 3_600)
}

let testMatcher = ProjectMatcher([
    ProjectDefinition(name: "Alpha", patterns: ["alpha\\.example"]),
    ProjectDefinition(name: "Beta", patterns: ["beta-project"]),
    ProjectDefinition(name: "Gamma", patterns: ["gamma\\.example"]),
])

func testContext(home: URL, machine: String = "test-mac") -> ReaderContext {
    ReaderContext(home: home, machine: machine, matcher: testMatcher, me: ["Rivera"],
                  timeZone: TimeZone(identifier: "UTC")!)
}

/// A temporary home folder with fixture stores and made-up data.
final class FixtureHome {
    let root: URL
    var home: URL { root.appendingPathComponent("home") }
    private let fm = FileManager.default

    init() throws {
        root = fm.temporaryDirectory.appendingPathComponent("mac-usage-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: home, withIntermediateDirectories: true)
    }

    func cleanup() {
        try? fm.removeItem(at: root)
    }

    func setPermissions(_ permissions: Int, at url: URL) throws {
        try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
    }

    /// Writes Biome's ScreenTime.AppUsage data file.
    @discardableResult
    func writeBiome(entries: [(state: SEGBEntryState, stamp: Double, payload: Data)],
                    created: Date = dayOne) throws -> URL {
        let folder = home.appendingPathComponent("Library/Biome/streams/restricted/ScreenTime.AppUsage/local",
                                                 isDirectory: true)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = String(UInt64((created.timeIntervalSinceReferenceDate * 1_000_000).rounded()))
        let url = folder.appendingPathComponent(name)
        try SEGBWriter.file(entries, created: created.timeIntervalSinceReferenceDate).write(to: url)
        return url
    }

    /// Writes a Biome data file of start/end events.
    @discardableResult
    func writeBiomeSpells(_ spells: [(bundleID: String, start: Date, end: Date)],
                          created: Date = dayOne) throws -> URL {
        var entries: [(state: SEGBEntryState, stamp: Double, payload: Data)] = []
        for spell in spells {
            entries.append((.written, spell.start.timeIntervalSinceReferenceDate,
                            SEGBWriter.screenTimePayload(bundleID: spell.bundleID, date: spell.start, starting: true)))
            entries.append((.written, spell.end.timeIntervalSinceReferenceDate,
                            SEGBWriter.screenTimePayload(bundleID: spell.bundleID, date: spell.end, starting: false)))
        }
        return try writeBiome(entries: entries, created: created)
    }

    func screenTimeEntry(_ bundleID: String, at date: Date, starting: Bool) -> Data {
        SEGBWriter.screenTimePayload(bundleID: bundleID, date: date, starting: starting)
    }

    /// Writes a knowledgeC.db with the relevant tables and columns.
    func writeKnowledge(usage: [(bundleID: String, start: Date, end: Date)] = [],
                        synced: [(bundleID: String, start: Date, end: Date)] = [],
                        lit: [(start: Date, end: Date)] = []) throws {
        let url = home.appendingPathComponent("Library/Application Support/Knowledge/knowledgeC.db")
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else { throw CocoaError(.fileWriteUnknown) }
        defer { sqlite3_close(db) }
        func run(_ sql: String) throws {
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
                throw NSError(domain: "fixture", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
            }
        }
        try run("PRAGMA journal_mode=WAL")
        try run("""
            CREATE TABLE ZOBJECT (Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, ZSOURCE INTEGER, ZSTRUCTUREDMETADATA INTEGER,
              ZVALUEINTEGER INTEGER, ZSTARTDATE TIMESTAMP, ZENDDATE TIMESTAMP, ZSTREAMNAME VARCHAR, ZVALUESTRING VARCHAR);
            CREATE TABLE ZSTRUCTUREDMETADATA (Z_PK INTEGER PRIMARY KEY, Z_DKDIGITALHEALTHMETADATAKEY__ISUSAGETRUSTED INTEGER);
            CREATE TABLE ZSOURCE (Z_PK INTEGER PRIMARY KEY, ZBUNDLEID VARCHAR, ZDEVICEID VARCHAR);
            INSERT INTO ZSOURCE VALUES (1, NULL, 'DEVICE-FIXTURE-0001');
            """)
        var pk = 1
        func insert(_ item: (bundleID: String, start: Date, end: Date), source: Int?) throws {
            try run("INSERT INTO ZSTRUCTUREDMETADATA VALUES (\(pk), 1)")
            try run("""
                INSERT INTO ZOBJECT (Z_PK, ZSOURCE, ZSTRUCTUREDMETADATA, ZVALUEINTEGER, ZSTARTDATE, ZENDDATE,
                  ZSTREAMNAME, ZVALUESTRING)
                VALUES (\(pk), \(source.map(String.init) ?? "NULL"), \(pk), NULL,
                  \(item.start.timeIntervalSinceReferenceDate), \(item.end.timeIntervalSinceReferenceDate),
                  '/app/usage', '\(item.bundleID)')
                """)
            pk += 1
        }
        for item in usage { try insert(item, source: nil) }
        for item in synced { try insert(item, source: 1) }
        for session in lit {
            try run("""
                INSERT INTO ZOBJECT (Z_PK, ZSOURCE, ZSTRUCTUREDMETADATA, ZVALUEINTEGER, ZSTARTDATE, ZENDDATE,
                  ZSTREAMNAME, ZVALUESTRING)
                VALUES (\(pk), NULL, NULL, 1, \(session.start.timeIntervalSinceReferenceDate),
                  \(session.end.timeIntervalSinceReferenceDate), '/display/isBacklit', NULL)
                """)
            pk += 1
        }
    }

    /// Writes a Chromium-style History database under `relativeFolder` (e.g. Google/Chrome/Default).
    @discardableResult
    func writeChromiumHistory(relativeFolder: String,
                              visits: [(url: String, title: String?, date: Date)]) throws -> URL {
        let url = home.appendingPathComponent("Library/Application Support/\(relativeFolder)/History")
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else { throw CocoaError(.fileWriteUnknown) }
        defer { sqlite3_close(db) }
        func run(_ sql: String) throws {
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
                throw NSError(domain: "fixture", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
            }
        }
        try run("CREATE TABLE urls (id INTEGER PRIMARY KEY, url TEXT, title TEXT);")
        try run("CREATE TABLE visits (id INTEGER PRIMARY KEY, url INTEGER, visit_time INTEGER);")
        var nextID = 1
        for visit in visits {
            let title = visit.title.map { "'\($0.replacingOccurrences(of: "'", with: "''"))'" } ?? "NULL"
            let escapedURL = visit.url.replacingOccurrences(of: "'", with: "''")
            let micros = Int64(((visit.date.timeIntervalSince1970 + 11_644_473_600) * 1_000_000).rounded())
            try run("INSERT INTO urls (id, url, title) VALUES (\(nextID), '\(escapedURL)', \(title));")
            try run("INSERT INTO visits (id, url, visit_time) VALUES (\(nextID), \(nextID), \(micros));")
            nextID += 1
        }
        return url
    }

    /// Writes a Safari History.db.
    @discardableResult
    func writeSafariHistory(visits: [(url: String, title: String?, date: Date)]) throws -> URL {
        let url = home.appendingPathComponent("Library/Safari/History.db")
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var db: OpaquePointer?
        guard sqlite3_open(url.path, &db) == SQLITE_OK, let db else { throw CocoaError(.fileWriteUnknown) }
        defer { sqlite3_close(db) }
        func run(_ sql: String) throws {
            guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else {
                throw NSError(domain: "fixture", code: 1,
                              userInfo: [NSLocalizedDescriptionKey: String(cString: sqlite3_errmsg(db))])
            }
        }
        try run("CREATE TABLE history_items (id INTEGER PRIMARY KEY, url TEXT);")
        try run("CREATE TABLE history_visits (id INTEGER PRIMARY KEY, history_item INTEGER, visit_time REAL, title TEXT);")
        var nextID = 1
        for visit in visits {
            let title = visit.title.map { "'\($0.replacingOccurrences(of: "'", with: "''"))'" } ?? "NULL"
            let escapedURL = visit.url.replacingOccurrences(of: "'", with: "''")
            try run("INSERT INTO history_items (id, url) VALUES (\(nextID), '\(escapedURL)');")
            try run("""
                INSERT INTO history_visits (id, history_item, visit_time, title)
                VALUES (\(nextID), \(nextID), \(visit.date.timeIntervalSinceReferenceDate), \(title));
                """)
            nextID += 1
        }
        return url
    }
}

class MacUsageTestCase: XCTestCase {
    private var fixtures: [FixtureHome] = []

    func makeFixture() throws -> FixtureHome {
        let fixture = try FixtureHome()
        fixtures.append(fixture)
        return fixture
    }

    override func tearDown() {
        for fixture in fixtures {
            try? fixture.setPermissions(0o755, at: fixture.home)
            fixture.cleanup()
        }
        fixtures = []
        super.tearDown()
    }
}
