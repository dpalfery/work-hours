import CoreFoundation
import Foundation
import HoursApp
import HoursCore
import XCTest

private struct MiniSchemaValidator {
    let root: [String: Any]

    func accepts(_ value: Any) -> Bool {
        validate(value, schema: root)
    }

    private func validate(_ value: Any, schema: Any) -> Bool {
        guard let dict = schema as? [String: Any] else { return true }
        if let ref = dict["$ref"] as? String, ref.hasPrefix("#/$defs/") {
            let name = String(ref.dropFirst("#/$defs/".count))
            guard let defs = root["$defs"] as? [String: Any], let target = defs[name] else { return false }
            return validate(value, schema: target)
        }
        if let type = dict["type"] {
            if !matchesType(value, type) { return false }
        }
        if let values = dict["enum"] as? [Any] {
            if !values.contains(where: { sameJSON($0, value) }) { return false }
        }
        if let const = dict["const"] {
            if !sameJSON(const, value) { return false }
        }
        if let object = value as? [String: Any] {
            if let required = dict["required"] as? [String] {
                for key in required where object[key] == nil { return false }
            }
            if let properties = dict["properties"] as? [String: Any] {
                for (key, subschema) in properties {
                    if let child = object[key], !validate(child, schema: subschema) { return false }
                }
            }
            if let additional = dict["additionalProperties"] as? Bool, additional == false {
                let allowed = Set((dict["properties"] as? [String: Any] ?? [:]).keys)
                if object.keys.contains(where: { !allowed.contains($0) }) { return false }
            }
        }
        if let array = value as? [Any] {
            if let items = dict["items"] {
                for item in array where !validate(item, schema: items) { return false }
            }
        }
        if let string = value as? String {
            if let minLength = dict["minLength"] as? Int, string.count < minLength { return false }
            if let pattern = dict["pattern"] as? String,
               let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(string.startIndex..., in: string)
                if regex.firstMatch(in: string, options: [], range: range) == nil { return false }
            }
        }
        if let number = jsonNumber(value) {
            if let minimum = dict["minimum"] as? Double, number < minimum { return false }
            if let maximum = dict["maximum"] as? Double, number > maximum { return false }
        }
        return true
    }

    private func matchesType(_ value: Any, _ type: Any) -> Bool {
        if let list = type as? [Any] {
            return list.contains { matchesType(value, $0) }
        }
        guard let name = type as? String else { return true }
        switch name {
        case "object": return value is [String: Any]
        case "array": return value is [Any]
        case "string": return value is String
        case "boolean": return isBoolean(value)
        case "null": return value is NSNull
        case "integer":
            guard let number = jsonNumber(value) else { return false }
            return number.rounded() == number
        case "number": return jsonNumber(value) != nil
        default: return true
        }
    }

    private func isBoolean(_ value: Any) -> Bool {
        CFGetTypeID(value as CFTypeRef) == CFBooleanGetTypeID()
    }

    private func jsonNumber(_ value: Any) -> Double? {
        if isBoolean(value) { return nil }
        if let number = value as? NSNumber { return number.doubleValue }
        if let number = value as? Int { return Double(number) }
        if let number = value as? Double { return number }
        return nil
    }

    private func sameJSON(_ a: Any, _ b: Any) -> Bool {
        if isBoolean(a) || isBoolean(b) {
            return (a as? Bool) == (b as? Bool)
        }
        if let an = jsonNumber(a), let bn = jsonNumber(b) { return an == bn }
        if let aString = a as? String, let bString = b as? String { return aString == bString }
        if a is NSNull && b is NSNull { return true }
        return false
    }
}

final class SetupDocsTests: XCTestCase {
    private var root: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func loadJSON(_ relative: String) throws -> Any {
        let data = try Data(contentsOf: root.appending(path: relative))
        return try JSONSerialization.jsonObject(with: data)
    }

    private func validator() throws -> MiniSchemaValidator {
        let schema = try loadJSON("docs/setup-file.schema.json")
        return MiniSchemaValidator(root: try XCTUnwrap(schema as? [String: Any]))
    }

    private func data(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object)
    }

    func testSchemaAndDecoderAcceptAndRefuseTheSameExamples() throws {
        let validator = try validator()
        let validFull: [String: Any] = [
            "version": 1,
            "me": ["rivera"],
            "projects": [["name": "LARK", "patterns": ["lark"]]],
            "codes": [["code": "LARK", "name": "Lark", "details": "Client work",
                       "projects": ["LARK"], "active": true]],
            "rules": [[
                "id": "11111111-1111-4111-8111-111111111111",
                "name": "LARK rule",
                "enabled": true,
                "action": "assign",
                "match": ["projects": ["LARK"]],
                "when": ["days": ["mon"], "from": "09:00", "to": "17:00"],
                "assign": [["code": "LARK", "maxHoursPerDay": 2]],
                "leftover": "review",
                "outsideWindow": "nextRule",
            ]],
            "sources": [
                "off": ["Copilot"],
                "codeFolders": ["~/git", "~/Code"],
                "workday": ["days": ["mon", "tue"], "from": "08:00", "to": "18:00"],
                "transcripts": [["name": "Calls", "path": "~/Notes/{project}/calls/*.md",
                                 "dateField": "date", "titleField": "title", "idField": "call_id"]],
                "timelines": [["name": "Journal", "path": "~/Notes/{date}.md",
                               "heading": "Timeline of the Day", "counts": "attended",
                               "projectFields": ["Project"], "meetingWords": ["call"],
                               "noteWords": ["email"], "skipWords": []]],
                "documents": [["name": "Documents", "path": "~/Documents",
                               "types": ["md"], "skipFolders": ["archive"],
                               "sharedFolders": ["Shortcuts"]]],
            ],
        ]
        let examples: [Any] = [
            ["version": 1],
            validFull,
            ["version": 1, "sources": ["workday": ["from": "09:00"]]],
            ["version": 1, "sources": ["transcripts": [["name": "Calls"]]]],
            ["version": 1, "futureKey": true, "sources": ["futureSourceKey": 3]],
            [] as [Any],
            ["version": 2],
            ["version": 0],
            [String: Any](),
            ["version": "1"],
            ["version": 1, "projects": "nope"],
            ["version": 1, "projects": [["name": "X"]]],
            ["version": 1, "codes": [["code": "X", "name": "X"]]],
            ["version": 1, "codes": [["code": "X"]]],
            ["version": 1, "rules": [["name": "r"]]],
            ["version": 1, "projects": [["name": "P", "patterns": ["p"]]], "codes": [["code": "X", "name": "X"]],
             "rules": [["id": "11111111-1111-4111-8111-111111111111", "name": "r",
                        "match": ["projects": ["P"]], "assign": [["code": "X"]]]]],
            ["version": 1, "sources": ["timelines": [["name": "J", "path": "~/a.md"]]]],
            ["version": 1, "rules": [[
                "id": "11111111-1111-4111-8111-111111111111",
                "name": "r", "enabled": true, "action": "nope",
                "match": ["projects": []], "when": ["days": ["mon"]],
                "assign": [], "leftover": "review", "outsideWindow": "nextRule",
            ]]],
            ["version": 1, "sources": ["transcripts": [String: Any]()]],
            ["version": 1, "sources": ["workday": ["days": ["funday"]]]],
            ["version": 1, "sources": ["transcripts": [["name": 1]]]],
            ["version": 1, "projects": [["name": "X", "patterns": [1]]]],
        ]
        for (index, example) in examples.enumerated() {
            let json = try data(example)
            let schemaAccepts = validator.accepts(example)
            let decoderAccepts = (try? SetupFile.decode(json)).map { SetupValidation.problems(in: $0).isEmpty } ?? false
            XCTAssertEqual(schemaAccepts, decoderAccepts, "example \(index): \(example)")
        }
    }

    func testEveryJSONExampleInTheSetupDocumentsDecodesWithNoProblems() throws {
        let validator = try validator()
        let documents = [
            "docs/setup.md",
            "docs/setup-with-ai.md",
            "docs/skills/work-hours-setup/SKILL.md",
        ]
        var count = 0
        for path in documents {
            let text = try String(contentsOf: root.appending(path: path), encoding: .utf8)
            for block in Self.jsonBlocks(in: text) {
                count += 1
                let data = Data(block.utf8)
                let setup = try SetupFile.decode(data)
                let problems = SetupValidation.problems(in: setup)
                XCTAssertTrue(problems.isEmpty, "\(path): \(problems)")
                let object = try JSONSerialization.jsonObject(with: data)
                XCTAssertTrue(validator.accepts(object), "\(path): schema refused an example")
            }
        }
        XCTAssertGreaterThanOrEqual(count, 3)
    }

    private static func jsonBlocks(in text: String) -> [String] {
        var blocks: [String] = []
        var inJSON = false
        var current: [String] = []
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !inJSON {
                if trimmed == "```json" {
                    inJSON = true
                    current = []
                }
            } else if trimmed == "```" {
                blocks.append(current.joined(separator: "\n"))
                inJSON = false
            } else {
                current.append(line)
            }
        }
        return blocks
    }

    func testSetupDocumentsListKeysDefaultsAndLinks() throws {
        let setup = try String(contentsOf: root.appending(path: "docs/setup.md"), encoding: .utf8)
        for key in ["version", "me", "projects", "codes", "rules", "sources", "off", "codeFolders",
                    "workday", "transcripts", "timelines", "documents", "dateField", "titleField",
                    "idField", "heading", "counts", "projectFields", "meetingWords", "noteWords",
                    "skipWords", "types", "skipFolders", "sharedFolders"] {
            XCTAssertTrue(setup.contains("`\(key)`"), "missing key \(key)")
        }
        let readme = try String(contentsOf: root.appending(path: "README.md"), encoding: .utf8)
        for link in ["docs/setup.md", "docs/setup-file.schema.json", "docs/setup-with-ai.md",
                     "docs/skills/work-hours-setup/SKILL.md"] {
            XCTAssertTrue(readme.contains(link), "README missing \(link)")
        }
    }

    func testSkillFrontMatterAndRequiredSteps() throws {
        let path = "docs/skills/work-hours-setup/SKILL.md"
        let text = try String(contentsOf: root.appending(path: path), encoding: .utf8)
        let lines = text.components(separatedBy: "\n")
        XCTAssertEqual(lines.first, "---")
        guard let close = lines.dropFirst().firstIndex(of: "---") else {
            return XCTFail("skill front matter is not closed")
        }
        let front = lines[1..<close].joined(separator: "\n")
        XCTAssertTrue(front.contains("name: work-hours-setup"))
        XCTAssertTrue(front.contains("description: "))
        let lower = text.lowercased()
        for phrase in ["provider", "before opening any note", "folder and file **names**",
                       "hoursctl setup scan", "hoursctl setup check", "hoursctl setup try",
                       "chmod 600", "outside any git repository",
                       "explain the result", "import", "never edit the app's database",
                       "never grant", "never upload", "never", "client names"] {
            XCTAssertTrue(lower.contains(phrase.lowercased()), "skill missing: \(phrase)")
        }
        for topic in ["clients or projects", "words", "time codes", "rules", "private", "notes and calls",
                      "working hours"] {
            XCTAssertTrue(lower.contains(topic), "skill missing topic: \(topic)")
        }
    }
}
