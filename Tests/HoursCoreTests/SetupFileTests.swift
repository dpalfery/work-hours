import Foundation
import XCTest
@testable import HoursCore

final class SetupFileTests: XCTestCase {
    private let sampleRule = Rule(
        id: UUID(uuidString: "11111111-1111-4111-8111-111111111111")!,
        name: "Lark weekdays",
        match: .init(projects: ["LARK"]),
        when: .init(days: Weekday.workdays, from: "09:00", to: "17:00"),
        assign: [.init(code: "LARK", maxHoursPerDay: 2)]
    )

    private var sample: SetupFile {
        SetupFile(version: 1,
                  me: ["rivera", "rivera@example.com"],
                  projects: [ProjectDefinition(name: "LARK", patterns: ["lark insurance", "one/two"])],
                  codes: [TimeCode(code: "LARK", name: "Lark Insurance", details: "Client work",
                                   projects: ["LARK"], active: true)],
                  rules: [sampleRule])
    }

    func testRoundTripIsPrettySortedAndKeepsSlashes() throws {
        let data = try sample.encode()
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.contains("\n"))
        XCTAssertTrue(text.contains("one/two"))
        XCTAssertFalse(text.contains("one\\/two"))
        let keys = ["\"codes\"", "\"me\"", "\"projects\"", "\"rules\"", "\"version\""]
        let positions = try keys.map { key in
            try XCTUnwrap(text.range(of: "\n  " + key + " :"), "missing \(key)").lowerBound
        }
        XCTAssertEqual(positions, positions.sorted())
        XCTAssertEqual(try SetupFile.decode(data), sample)
        XCTAssertEqual(try SetupFile.encode(sample), data)
    }

    func testPartialFileLeavesMissingListsNil() throws {
        let data = Data(#"{"version":1,"me":["rivera"]}"#.utf8)
        let file = try SetupFile.decode(data)
        XCTAssertEqual(file.version, 1)
        XCTAssertEqual(file.me, ["rivera"])
        XCTAssertNil(file.projects)
        XCTAssertNil(file.codes)
        XCTAssertNil(file.rules)
    }

    func testUnknownKeysAreIgnored() throws {
        let data = Data("""
        {"version":1,"me":["rivera"],"sources":{"folders":["x"]},"futureField":true,
         "projects":[{"name":"LARK","patterns":["lark"],"laterField":3}]}
        """.utf8)
        let file = try SetupFile.decode(data)
        XCTAssertEqual(file.me, ["rivera"])
        XCTAssertEqual(file.projects, [ProjectDefinition(name: "LARK", patterns: ["lark"])])
    }

    func testNewerVersionAndBadVersionAreRefused() throws {
        let newer = Data(#"{"version":2,"me":["rivera"]}"#.utf8)
        XCTAssertThrowsError(try SetupFile.decode(newer)) { error in
            XCTAssertEqual(error as? SetupFileError, .unsupportedVersion(2))
        }
        let older = Data(#"{"version":0}"#.utf8)
        XCTAssertThrowsError(try SetupFile.decode(older)) { error in
            XCTAssertEqual(error as? SetupFileError, .unsupportedVersion(0))
        }
    }

    func testInvalidJSONIsRefused() {
        XCTAssertThrowsError(try SetupFile.decode(Data("not json".utf8))) { error in
            guard case .invalid = error as? SetupFileError else {
                return XCTFail("expected invalid setup file error")
            }
        }
    }

    func testReaderContextMeAndOneDriveFolders() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("HoursCoreTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let cloud = root.appending(path: "Library/CloudStorage")
        for name in ["OneDrive-Contoso", "OneDrive - Other", "OneDrivePersonal", "NotOneDrive"] {
            try FileManager.default.createDirectory(at: cloud.appending(path: name),
                                                    withIntermediateDirectories: true)
        }
        let context = ReaderContext(home: root, machine: "TestMac",
                                    matcher: ProjectMatcher([ProjectDefinition(name: "P", patterns: ["p"])]),
                                    me: ["Rivera", "sam@example.com"])
        XCTAssertEqual(Set(context.oneDrives.map(\.lastPathComponent)),
                       ["OneDrive-Contoso", "OneDrive - Other", "OneDrivePersonal"])
        XCTAssertTrue(context.isMe("Alice RIVERA"))
        XCTAssertTrue(context.isMe("SAM@example.com"))
        XCTAssertFalse(context.isMe("Bob"))

        let empty = ReaderContext(home: root, machine: "TestMac", matcher: ProjectMatcher())
        XCTAssertFalse(empty.isMe("Alice Rivera"))
        XCTAssertFalse(empty.isMe("sam@example.com"))
    }
}
