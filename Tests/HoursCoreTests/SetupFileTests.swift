import Foundation
import Testing
@testable import HoursCore

final class SetupFileTests {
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

    @Test func testRoundTripIsPrettySortedAndKeepsSlashes() throws {
        let data = try sample.encode()
        let text = try #require(String(data: data, encoding: .utf8))
        #expect(text.contains("\n"))
        #expect(text.contains("one/two"))
        #expect(!(text.contains("one\\/two")))
        let keys = ["\"codes\"", "\"me\"", "\"projects\"", "\"rules\"", "\"version\""]
        let positions = try keys.map { key in
            try #require(text.range(of: "\n  " + key + " :"), "missing \(key)").lowerBound
        }
        #expect(positions == positions.sorted())
        #expect(try SetupFile.decode(data) == sample)
        #expect(try SetupFile.encode(sample) == data)
    }

    @Test func testPartialFileLeavesMissingListsNil() throws {
        let data = Data(#"{"version":1,"me":["rivera"]}"#.utf8)
        let file = try SetupFile.decode(data)
        #expect(file.version == 1)
        #expect(file.me == ["rivera"])
        #expect(file.projects == nil)
        #expect(file.codes == nil)
        #expect(file.rules == nil)
    }

    @Test func testUnknownKeysAreIgnored() throws {
        let data = Data("""
        {"version":1,"me":["rivera"],"sources":{"folders":["x"]},"futureField":true,
         "projects":[{"name":"LARK","patterns":["lark"],"laterField":3}]}
        """.utf8)
        let file = try SetupFile.decode(data)
        #expect(file.me == ["rivera"])
        #expect(file.projects == [ProjectDefinition(name: "LARK", patterns: ["lark"])])
    }

    @Test func testNewerVersionAndBadVersionAreRefused() throws {
        let newer = Data(#"{"version":2,"me":["rivera"]}"#.utf8)
                let thrownError = #expect(throws: (any Error).self) { try SetupFile.decode(newer) }
        if let error = thrownError {
            #expect(error as? SetupFileError == .unsupportedVersion(2))
        
        } else {
            Issue.record("expected an error to be thrown")
        }
        let older = Data(#"{"version":0}"#.utf8)
                let thrownError2 = #expect(throws: (any Error).self) { try SetupFile.decode(older) }
        if let error = thrownError2 {
            #expect(error as? SetupFileError == .unsupportedVersion(0))
        
        } else {
            Issue.record("expected an error to be thrown")
        }
    }

    @Test func testInvalidJSONIsRefused() {
                let thrownError = #expect(throws: (any Error).self) { try SetupFile.decode(Data("not json".utf8)) }
        if let error = thrownError {
            guard case .invalid = error as? SetupFileError else {
                Issue.record("expected invalid setup file error")
                return
            }
        
        } else {
            Issue.record("expected an error to be thrown")
        }
    }

    @Test func testReaderContextMeAndOneDriveFolders() throws {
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
        #expect(Set(context.oneDrives.map(\.lastPathComponent)) == ["OneDrive-Contoso", "OneDrive - Other", "OneDrivePersonal"])
        #expect(context.isMe("Alice RIVERA"))
        #expect(context.isMe("SAM@example.com"))
        #expect(!(context.isMe("Bob")))

        let empty = ReaderContext(home: root, machine: "TestMac", matcher: ProjectMatcher())
        #expect(!(empty.isMe("Alice Rivera")))
        #expect(!(empty.isMe("sam@example.com")))
    }
}
