import XCTest
import HoursCore
@testable import SessionReaders

final class SessionReadersTests: XCTestCase {
    private var root: URL = FileManager.default.temporaryDirectory
    private let fm = FileManager.default
    private let matcher = ProjectMatcher([
        ProjectDefinition(name: "Alpha", patterns: ["alpha"]),
        ProjectDefinition(name: "Beta", patterns: ["beta"]),
    ])
    private let startEpoch: TimeInterval = 1_767_225_600 // 2026-01-01T00:00:00Z

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appending(path: "session-readers-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: root)
    }

    // MARK: - Helpers

    private var interval: DateInterval {
        DateInterval(start: at(0), duration: 3600)
    }

    private func at(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: startEpoch + seconds)
    }

    private func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter.string(from: date)
    }

    private func millis(_ date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1000).rounded())
    }

    private func timeKey(_ date: Date) -> String {
        String(millis(date))
    }

    private func context() -> ReaderContext {
        ReaderContext(home: root, machine: "mac-test", matcher: matcher,
                      me: ["tester"], timeZone: TimeZone(identifier: "UTC")!)
    }

    @discardableResult
    private func write(_ relative: String, _ content: String) throws -> URL {
        let url = root.appending(path: relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try content.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @discardableResult
    private func writeLines(_ relative: String, _ lines: [String]) throws -> URL {
        try write(relative, lines.joined(separator: "\n") + "\n")
    }

    private func jsonLine(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object)
        return String(decoding: data, as: UTF8.self)
    }

    @discardableResult
    private func createDatabase(at relative: String, sql: String) throws -> URL {
        let url = root.appending(path: relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sqlite3")
        process.arguments = [url.path, sql]
        let errorPipe = Pipe()
        process.standardError = errorPipe
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            let data = errorPipe.fileHandleForReading.readDataToEndOfFile()
            XCTFail("sqlite3 failed: \(String(decoding: data, as: UTF8.self))")
        }
        return url
    }

    private func prompts(_ events: [Evidence]) -> [Evidence] {
        events.filter { $0.kind == .prompt }
    }

    private func agents(_ events: [Evidence]) -> [Evidence] {
        events.filter { $0.kind == .agentActivity }
    }

    // MARK: - Claude

    func testClaudeTypedAgainstAutomatedAndCollapse() throws {
        let lines = [
            try jsonLine([
                "type": "user", "uuid": "u1", "timestamp": iso(at(60)),
                "cwd": "/Users/dev/git/alpha", "origin": ["kind": "human"],
                "message": ["role": "user", "content": "Fix the alpha build"],
            ]),
            try jsonLine([
                "type": "assistant", "uuid": "a1", "timestamp": iso(at(90)),
                "cwd": "/Users/dev/git/alpha",
                "message": ["role": "assistant", "content": "working"],
            ]),
            try jsonLine([
                "type": "user", "uuid": "u2", "timestamp": iso(at(120)),
                "cwd": "/Users/dev/git/alpha", "origin": ["kind": "automation"],
                "message": ["role": "user", "content": "tool output"],
            ]),
            try jsonLine([
                "type": "user", "uuid": "u3", "timestamp": iso(at(360)),
                "cwd": "/Users/dev/git/alpha", "origin": ["kind": "human"],
                "message": ["role": "user", "content": String(repeating: "x", count: 100)],
            ]),
            try jsonLine([
                "type": "assistant", "uuid": "a2", "timestamp": iso(at(370)),
                "cwd": "/Users/dev/git/alpha",
                "message": ["role": "assistant", "content": "more"],
            ]),
        ]
        try writeLines(".claude/projects/-Users-dev-git-alpha/s1.jsonl", lines)

        let result = try ClaudeReader().read(interval, context: context())
        let foundPrompts = prompts(result.evidence)
        let foundAgents = agents(result.evidence)
        XCTAssertEqual(foundPrompts.count, 2)
        XCTAssertEqual(foundAgents.count, 2)
        XCTAssertEqual(result.evidence.count, 4)
        XCTAssertTrue(result.warnings.isEmpty)

        XCTAssertEqual(foundPrompts[0].id, Evidence.id(.prompt, "claude", "u1", "mac-test"))
        XCTAssertEqual(foundPrompts[0].start, at(60))
        XCTAssertEqual(foundPrompts[0].project, "Alpha")
        XCTAssertEqual(foundPrompts[0].machine, "mac-test")
        XCTAssertEqual(foundPrompts[0].localDetail, "Fix the alpha build")
        XCTAssertEqual(foundPrompts[1].id, Evidence.id(.prompt, "claude", "u3", "mac-test"))
        XCTAssertEqual(foundPrompts[1].start, at(360))
        XCTAssertEqual(foundPrompts[1].localDetail, String(repeating: "x", count: 80))

        XCTAssertEqual(foundAgents.map(\.start), [at(0), at(300)])
        XCTAssertEqual(foundAgents.map(\.project), ["Alpha", "Alpha"])
        XCTAssertTrue(foundAgents.allSatisfy { $0.localDetail == nil })
    }

    func testClaudeTimerMarkedHumanIsNotTyped() throws {
        func line(_ uuid: String, _ text: String, at seconds: TimeInterval) throws -> String {
            try jsonLine(["type": "user", "uuid": uuid, "timestamp": iso(at(seconds)), "cwd": "/Users/dev/git/alpha",
                          "origin": ["kind": "human"], "message": ["role": "user", "content": text]])
        }
        try writeLines(".claude/projects/-Users-dev-git-alpha/timer.jsonl", [
            try line("timer", "<wake reason=\"check\">Check the build</wake>", at: 60),
            try line("real", "<system-reminder>note</system-reminder> Fix it", at: 120),
        ])
        let result = try ClaudeReader().read(interval, context: context())
        XCTAssertEqual(prompts(result.evidence).map(\.id), [Evidence.id(.prompt, "claude", "real", "mac-test")])
    }

    func testClaudeOldFileWithoutOrigin() throws {
        let lines = [
            try jsonLine([
                "type": "user", "uuid": "side", "timestamp": iso(at(60)),
                "cwd": "/Users/dev/git/alpha", "isSidechain": true,
                "message": ["role": "user", "content": "side prompt"],
            ]),
            try jsonLine([
                "type": "user", "uuid": "meta", "timestamp": iso(at(61)),
                "cwd": "/Users/dev/git/alpha", "isMeta": true,
                "message": ["role": "user", "content": "meta markdown"],
            ]),
            try jsonLine([
                "type": "user", "uuid": "tool", "timestamp": iso(at(62)),
                "cwd": "/Users/dev/git/alpha",
                "message": ["role": "user", "content": [["type": "tool_result", "content": "x"]]],
            ]),
            try jsonLine([
                "type": "user", "uuid": "cmd", "timestamp": iso(at(63)),
                "cwd": "/Users/dev/git/alpha",
                "message": ["role": "user", "content": "<command-name>/clear</command-name>"],
            ]),
            try jsonLine([
                "type": "assistant", "uuid": "asst", "timestamp": iso(at(64)),
                "cwd": "/Users/dev/git/alpha",
                "message": ["role": "assistant", "content": "ok"],
            ]),
            try jsonLine([
                "type": "user", "uuid": "real", "timestamp": iso(at(120)),
                "cwd": "/Users/dev/git/alpha",
                "message": ["role": "user", "content": "Please fix the alpha bug"],
            ]),
        ]
        try writeLines(".claude/projects/-Users-dev-git-alpha/old.jsonl", lines)

        let result = try ClaudeReader().read(interval, context: context())
        XCTAssertEqual(prompts(result.evidence).count, 1)
        XCTAssertEqual(prompts(result.evidence).first?.id, Evidence.id(.prompt, "claude", "real", "mac-test"))
        XCTAssertEqual(prompts(result.evidence).first?.localDetail, "Please fix the alpha bug")
        XCTAssertEqual(agents(result.evidence).count, 1)
    }

    func testClaudeFolderChangeMidSession() throws {
        let lines = [
            try jsonLine([
                "type": "user", "uuid": "a1", "timestamp": iso(at(60)),
                "cwd": "/Users/dev/git/alpha", "origin": ["kind": "human"],
                "message": ["role": "user", "content": "alpha one"],
            ]),
            try jsonLine([
                "type": "user", "uuid": "b1", "timestamp": iso(at(120)),
                "cwd": "/Users/dev/git/beta", "origin": ["kind": "human"],
                "message": ["role": "user", "content": "beta one"],
            ]),
            try jsonLine([
                "type": "assistant", "uuid": "aa", "timestamp": iso(at(370)),
                "cwd": "/Users/dev/git/alpha",
                "message": ["role": "assistant", "content": "alpha work"],
            ]),
            try jsonLine([
                "type": "assistant", "uuid": "ab", "timestamp": iso(at(380)),
                "cwd": "/Users/dev/git/beta",
                "message": ["role": "assistant", "content": "beta work"],
            ]),
        ]
        try writeLines(".claude/projects/-Users-dev-git-alpha/change.jsonl", lines)

        let result = try ClaudeReader().read(interval, context: context())
        XCTAssertEqual(prompts(result.evidence).map(\.project), ["Alpha", "Beta"])
        XCTAssertEqual(agents(result.evidence).map(\.project), ["Alpha", "Beta"])
    }

    func testClaudeNeutralFolderResolvedByMentions() throws {
        let resolved = [
            try jsonLine([
                "type": "user", "uuid": "n1", "timestamp": iso(at(60)),
                "cwd": "/Users/dev/scratch-workspaces/neutral", "origin": ["kind": "human"],
                "message": ["role": "user", "content": "Fix /git/alpha/a.swift and /git/alpha/b.swift and /git/alpha/c.swift"],
            ]),
            try jsonLine([
                "type": "assistant", "uuid": "n2", "timestamp": iso(at(70)),
                "cwd": "/Users/dev/scratch-workspaces/neutral",
                "message": ["role": "assistant", "content": "also see /git/beta/x.swift"],
            ]),
        ]
        try writeLines(".claude/projects/-private-tmp-scratch/s3.jsonl", resolved)

        let result = try ClaudeReader().read(interval, context: context())
        XCTAssertEqual(prompts(result.evidence).first?.project, "Alpha")
        XCTAssertEqual(agents(result.evidence).first?.project, "Alpha")

        let unresolved = [
            try jsonLine([
                "type": "user", "uuid": "n3", "timestamp": iso(at(200)),
                "cwd": "/Users/dev/scratch-workspaces/neutral", "origin": ["kind": "human"],
                "message": ["role": "user", "content": "only /git/beta/x.swift and /git/beta/y.swift"],
            ]),
        ]
        try writeLines(".claude/projects/-private-tmp-scratch/s4.jsonl", unresolved)

        let second = try ClaudeReader().read(interval, context: context())
        let neutral = prompts(second.evidence).first { $0.start == at(200) }
        XCTAssertNotNil(neutral)
        XCTAssertNil(neutral?.project)
    }

    func testMentionPathsUseConfiguredCodeFolders() {
        let matcher = ProjectMatcher([ProjectDefinition(name: "Alpha", patterns: ["alpha"])],
                                     codeFolders: ["~/work/code"], home: URL(fileURLWithPath: "/Users/x"))
        var counter = MentionCounter(matcher: matcher)
        counter.add([
            "/Users/x/work/code/alpha/a.swift and /Users/x/work/code/alpha/b.swift",
            "/Users/x/work/code/alpha/c.swift and /Users/x/git/alpha/d.swift",
        ].joined(separator: "\n"))
        XCTAssertEqual(counter.project, "Alpha")
    }

    func testMentionPathsAcceptAnyOneDriveFolderForm() {
        let matcher = ProjectMatcher([ProjectDefinition(name: "Alpha", patterns: ["alpha"])])
        var counter = MentionCounter(matcher: matcher)
        let text = [
            "/Users/x/Library/CloudStorage/OneDrive-Contoso/Notes/alpha/a.md",
            "/Users/x/Library/CloudStorage/OneDrive - Big Name/Notes/alpha/b.md",
            "/Users/x/Library/CloudStorage/OneDrive - Other/alpha/c.md",
            "/Users/x/Library/CloudStorage/OneDrive-Contoso/alpha/d.md",
        ].joined(separator: "\n")
        counter.add(text)
        XCTAssertEqual(counter.project, "Alpha")
    }

    func testClaudeDamagedLineKeepsRestAndHidesContent() throws {
        let lines = [
            try jsonLine([
                "type": "user", "uuid": "d1", "timestamp": iso(at(60)),
                "cwd": "/Users/dev/git/alpha", "origin": ["kind": "human"],
                "message": ["role": "user", "content": "secret prompt phrase"],
            ]),
            "{\"broken\": ",
            try jsonLine([
                "type": "user", "uuid": "d2", "timestamp": iso(at(120)),
                "cwd": "/Users/dev/git/alpha", "origin": ["kind": "human"],
                "message": ["role": "user", "content": "after damage"],
            ]),
        ]
        try writeLines(".claude/projects/-Users-dev-git-alpha/damaged.jsonl", lines)

        let result = try ClaudeReader().read(interval, context: context())
        XCTAssertEqual(prompts(result.evidence).map(\.localDetail), ["secret prompt phrase", "after damage"])
        XCTAssertFalse(result.warnings.isEmpty)
        XCTAssertTrue(result.warnings.allSatisfy { !$0.contains("secret prompt phrase") })
    }

    func testClaudeIntervalEdgesAndOldFileSkipped() throws {
        var lines: [String] = []
        for (index, seconds) in [-1.0, 0, 3599, 3600].enumerated() {
            lines.append(try jsonLine([
                "type": "user", "uuid": "e\(index)", "timestamp": iso(at(seconds)),
                "cwd": "/Users/dev/git/alpha", "origin": ["kind": "human"],
                "message": ["role": "user", "content": "edge \(index)"],
            ]))
        }
        try writeLines(".claude/projects/-Users-dev-git-alpha/edges.jsonl", lines)

        let oldFile = try writeLines(".claude/projects/-Users-dev-git-alpha/old-mtime.jsonl", [
            try jsonLine([
                "type": "user", "uuid": "old", "timestamp": iso(at(60)),
                "cwd": "/Users/dev/git/alpha", "origin": ["kind": "human"],
                "message": ["role": "user", "content": "old file"],
            ]),
        ])
        try fm.setAttributes([.modificationDate: at(-3600)], ofItemAtPath: oldFile.path)

        let result = try ClaudeReader().read(interval, context: context())
        XCTAssertEqual(prompts(result.evidence).map(\.start), [at(0), at(3599)])
    }

    // MARK: - Codex

    func testCodexTypedSubagentIgnoredAndFolderChange() throws {
        let first = [
            try jsonLine([
                "type": "session_meta",
                "payload": ["cwd": "/Users/dev/git/alpha", "source": "cli"],
            ]),
            try jsonLine(["type": "turn_context", "payload": ["cwd": "/Users/dev/git/alpha"]]),
            try jsonLine([
                "type": "response_item", "timestamp": iso(at(60)),
                "payload": ["role": "user", "content": [["type": "input_text", "text": "Implement alpha"]]],
            ]),
            try jsonLine([
                "type": "response_item", "timestamp": iso(at(65)),
                "payload": ["role": "user", "content": [["text": "<environment_context>cwd</environment_context>"]]],
            ]),
            try jsonLine([
                "type": "response_item", "timestamp": iso(at(70)),
                "payload": ["role": "user", "content": [["text": "# AGENTS.md instructions"]]],
            ]),
            try jsonLine([
                "type": "response_item", "timestamp": iso(at(75)),
                "payload": ["role": "assistant", "content": [["text": "done"]]],
            ]),
            try jsonLine(["type": "turn_context", "payload": ["cwd": "/Users/dev/git/beta"]]),
            try jsonLine([
                "type": "response_item", "timestamp": iso(at(360)),
                "payload": ["role": "user", "content": [["text": "Beta task"]]],
            ]),
            try jsonLine([
                "type": "response_item", "timestamp": iso(at(370)),
                "payload": ["role": "assistant", "content": [["text": "beta reply"]]],
            ]),
            "not json at all",
        ]
        try writeLines(".codex/sessions/2026/01/01/rollout-1.jsonl", first)

        let second = [
            try jsonLine([
                "type": "session_meta",
                "payload": ["cwd": "/Users/dev/git/alpha", "source": ["subagent": "x"]],
            ]),
            try jsonLine([
                "type": "response_item", "timestamp": iso(at(120)),
                "payload": ["role": "user", "content": [["text": "subagent question"]]],
            ]),
        ]
        try writeLines(".codex/sessions/2026/01/01/rollout-2.jsonl", second)

        let result = try CodexReader().read(interval, context: context())
        let foundPrompts = prompts(result.evidence)
        XCTAssertEqual(foundPrompts.count, 2)
        XCTAssertEqual(foundPrompts.map(\.project), ["Alpha", "Beta"])
        XCTAssertEqual(foundPrompts.map(\.localDetail), ["Implement alpha", "Beta task"])
        XCTAssertEqual(foundPrompts[0].id, Evidence.id(.prompt, "codex", timeKey(at(60)), "mac-test"))
        XCTAssertTrue(foundPrompts.allSatisfy { $0.localDetail != "subagent question" })
        XCTAssertFalse(result.warnings.isEmpty)
        XCTAssertTrue(result.warnings.allSatisfy { !$0.contains("subagent question") })

        let foundAgents = agents(result.evidence)
        XCTAssertEqual(foundAgents.map(\.project), ["Alpha", "Beta"])
        XCTAssertEqual(foundAgents.map(\.start), [at(0), at(300)])
    }

    // MARK: - OpenCode

    func testOpenCodeSessionV2Tables() throws {
        let sql = """
            CREATE TABLE session_v2 (id TEXT, directory TEXT, parent_id TEXT);
            CREATE TABLE session_message (id TEXT, session_id TEXT, time_created INTEGER, type TEXT, data TEXT);
            INSERT INTO session_v2 VALUES ('s1', '/Users/dev/git/alpha', NULL);
            INSERT INTO session_v2 VALUES ('s2', '/Users/dev/git/beta', 's1');
            INSERT INTO session_message VALUES ('m1', 's1', \(millis(at(60))), 'user', '{"role":"user"}');
            INSERT INTO session_message VALUES ('m2', 's1', \(millis(at(120))), 'assistant', '{"role":"assistant"}');
            INSERT INTO session_message VALUES ('m3', 's2', \(millis(at(180))), 'user', '{"role":"user"}');
            INSERT INTO session_message VALUES ('m4', 's1', \(millis(at(240))), 'tool', '{}');
            """
        let db = try createDatabase(at: ".local/share/opencode/opencode.db", sql: sql)

        let result = try OpenCodeReader().read(interval, context: context())
        let foundPrompts = prompts(result.evidence)
        XCTAssertEqual(foundPrompts.count, 1)
        XCTAssertEqual(foundPrompts.first?.id, Evidence.id(.prompt, "opencode", "m1", "mac-test"))
        XCTAssertEqual(foundPrompts.first?.project, "Alpha")
        XCTAssertEqual(foundPrompts.first?.start, at(60))

        let foundAgents = agents(result.evidence)
        XCTAssertEqual(foundAgents.count, 2)
        XCTAssertEqual(foundAgents.map(\.project), ["Alpha", "Beta"])
        XCTAssertTrue(fm.fileExists(atPath: db.path))
    }

    func testOpenCodeOldMessageSessionTables() throws {
        let sql = """
            CREATE TABLE session (id TEXT, directory TEXT, parent_id TEXT);
            CREATE TABLE message (id TEXT, session_id TEXT, time_created INTEGER, data TEXT);
            INSERT INTO session VALUES ('s1', '/Users/dev/git/alpha', NULL);
            INSERT INTO session VALUES ('s2', '/Users/dev/git/beta', 's1');
            INSERT INTO session VALUES ('s3', '/Users/dev/scratch-workspaces/neutral', NULL);
            INSERT INTO message VALUES ('old1', 's1', \(millis(at(60))), '{"role":"user","content":"hello /git/alpha/a"}');
            INSERT INTO message VALUES ('old2', 's1', \(millis(at(120))), '{"role":"assistant","content":"done"}');
            INSERT INTO message VALUES ('old3', 's2', \(millis(at(180))), '{"role":"user","content":"child"}');
            INSERT INTO message VALUES ('old4', 's3', \(millis(at(240))), '{"role":"user","content":"see /git/beta/a /git/beta/b /git/beta/c"}');
            """
        try createDatabase(at: ".local/share/opencode/opencode.db", sql: sql)

        let result = try OpenCodeReader().read(interval, context: context())
        let foundPrompts = prompts(result.evidence)
        XCTAssertEqual(foundPrompts.map(\.id), [
            Evidence.id(.prompt, "opencode", "old1", "mac-test"),
            Evidence.id(.prompt, "opencode", "old4", "mac-test"),
        ])
        XCTAssertEqual(foundPrompts.map(\.project), ["Alpha", "Beta"])
        XCTAssertEqual(agents(result.evidence).map(\.project), ["Alpha", "Beta"])
    }

    // MARK: - Copilot

    func testCopilotCLIAndVSCode() throws {
        try write(".copilot/session-state/sess-1/workspace.yaml", "cwd: /Users/dev/git/alpha\n")
        try writeLines(".copilot/session-state/sess-1/events.jsonl", [
            try jsonLine([
                "type": "user.message", "id": "c1", "timestamp": iso(at(60)),
                "data": ["content": "alpha question"],
            ]),
            "not json",
            try jsonLine([
                "type": "user.message", "timestamp": iso(at(120)),
                "data": ["content": "second"],
            ]),
            try jsonLine([
                "type": "assistant.message", "timestamp": iso(at(130)),
                "data": ["content": "ignored reply"],
            ]),
        ])

        try write(".copilot/session-state/sess-2/workspace.yaml", "cwd: /Users/dev/scratch-workspaces/neutral\n")
        try writeLines(".copilot/session-state/sess-2/events.jsonl", [
            try jsonLine([
                "type": "user.message", "id": "c2", "timestamp": iso(at(180)),
                "data": ["content": "paths /git/beta/a /git/beta/b /git/beta/c"],
            ]),
        ])

        var expectedVSCode = 0
        let chats: [(app: String, project: String, timestamps: [TimeInterval])] = [
            ("Code", "Alpha", [240, 300, 240]),
            ("Code - Insiders", "Beta", [360]),
            ("Cursor", "Alpha", [420]),
        ]
        for chat in chats {
            let hash = chat.app.replacingOccurrences(of: " ", with: "-")
            try write("Library/Application Support/\(chat.app)/User/workspaceStorage/\(hash)/workspace.json",
                      "{\"folder\":\"file:///Users/dev/git/\(chat.project.lowercased())\"}")
            let requests = try chat.timestamps.map { timestamp in
                try jsonLine(["timestamp": millis(at(timestamp))])
            }
            try write("Library/Application Support/\(chat.app)/User/workspaceStorage/\(hash)/chatSessions/chat.json",
                      "{\"requests\":[\(requests.joined(separator: ","))]}")
            expectedVSCode += Set(chat.timestamps).count
        }

        let result = try CopilotReader().read(interval, context: context())
        let foundPrompts = prompts(result.evidence)
        let cli = foundPrompts.filter { $0.id == Evidence.id(.prompt, "copilot", "c1", "mac-test")
            || $0.id == Evidence.id(.prompt, "copilot", timeKey(at(120)), "mac-test")
            || $0.id == Evidence.id(.prompt, "copilot", "c2", "mac-test") }
        XCTAssertEqual(cli.count, 3)
        XCTAssertEqual(foundPrompts.first { $0.id == Evidence.id(.prompt, "copilot", "c1", "mac-test") }?.project, "Alpha")
        XCTAssertEqual(foundPrompts.first { $0.id == Evidence.id(.prompt, "copilot", "c1", "mac-test") }?.localDetail, "alpha question")
        XCTAssertEqual(foundPrompts.first { $0.id == Evidence.id(.prompt, "copilot", "c2", "mac-test") }?.project, "Beta")
        let vscode = foundPrompts.filter { $0.id == Evidence.id(.prompt, "vscode", timeKey(at(240)), "mac-test")
            || $0.id == Evidence.id(.prompt, "vscode", timeKey(at(300)), "mac-test")
            || $0.id == Evidence.id(.prompt, "vscode", timeKey(at(360)), "mac-test")
            || $0.id == Evidence.id(.prompt, "vscode", timeKey(at(420)), "mac-test") }
        XCTAssertEqual(vscode.count, expectedVSCode)
        XCTAssertEqual(vscode.first { $0.start == at(240) }?.project, "Alpha")
        XCTAssertEqual(vscode.first { $0.start == at(360) }?.project, "Beta")
        XCTAssertFalse(result.warnings.isEmpty)
        XCTAssertTrue(result.warnings.allSatisfy { !$0.contains("alpha question") })
    }

    // MARK: - Antigravity

    func testAntigravityTranscriptsAndHistory() throws {
        let sql = """
            CREATE TABLE conversation_summaries (conversation_id TEXT, workspace_uris TEXT);
            INSERT INTO conversation_summaries VALUES ('conv1', '["file:///Users/dev/git/alpha"]');
            """
        try createDatabase(at: ".gemini/antigravity/conversation_summaries.db", sql: sql)

        try writeLines(".gemini/antigravity/brain/conv1/.system_generated/logs/transcript.jsonl", [
            try jsonLine([
                "source": "USER_EXPLICIT", "created_at": iso(at(60)), "content": "build alpha",
            ]),
            "broken",
            try jsonLine([
                "source": "MODEL", "created_at": iso(at(90)), "content": "model output",
            ]),
            try jsonLine(["source": "USER_EXPLICIT", "created_at": iso(at(120))]),
        ])

        try writeLines(".gemini/antigravity/history.jsonl", [
            try jsonLine([
                "timestamp": millis(at(180)), "workspace": "/Users/dev/git/beta",
                "display": "beta history", "id": "h1",
            ]),
            try jsonLine([
                "timestamp": millis(at(-1)), "workspace": "/Users/dev/git/beta", "display": "before",
            ]),
            try jsonLine([
                "timestamp": millis(at(3600)), "workspace": "/Users/dev/git/beta", "display": "at end",
            ]),
        ])

        try writeLines(".gemini/antigravity-ide/history.jsonl", [
            try jsonLine([
                "timestamp": millis(at(240)), "workspace": "/Users/dev/git/alpha", "display": "ide history",
            ]),
        ])

        let result = try AntigravityReader().read(interval, context: context())
        let foundPrompts = prompts(result.evidence)
        XCTAssertEqual(foundPrompts.count, 4)
        XCTAssertEqual(foundPrompts.map(\.project), ["Alpha", "Alpha", "Beta", "Alpha"])
        XCTAssertEqual(foundPrompts.map(\.start), [at(60), at(120), at(180), at(240)])
        XCTAssertEqual(foundPrompts.first?.id, Evidence.id(.prompt, "antigravity", timeKey(at(60)), "mac-test"))
        XCTAssertEqual(foundPrompts.first?.localDetail, "build alpha")
        XCTAssertNil(foundPrompts[1].localDetail)
        XCTAssertEqual(foundPrompts.first { $0.start == at(180) }?.id,
                       Evidence.id(.prompt, "agy", "h1", "mac-test"))
        XCTAssertEqual(foundPrompts.first { $0.start == at(180) }?.localDetail, "beta history")
        XCTAssertFalse(result.warnings.isEmpty)
        XCTAssertTrue(result.warnings.allSatisfy { !$0.contains("build alpha") })
    }

    // MARK: - Rules added after the first review

    func testCodexOnlyFirstSessionMetaCounts() throws {
        try writeLines(".codex/sessions/2026/01/01/fork-a.jsonl", [
            try jsonLine([
                "type": "session_meta",
                "payload": ["cwd": "/Users/dev/git/alpha", "source": ["subagent": "x"]],
            ]),
            try jsonLine([
                "type": "response_item", "timestamp": iso(at(60)),
                "payload": ["role": "user", "content": [["text": "first question"]]],
            ]),
            try jsonLine([
                "type": "session_meta",
                "payload": ["cwd": "/Users/dev/git/beta", "source": "cli"],
            ]),
            try jsonLine([
                "type": "response_item", "timestamp": iso(at(70)),
                "payload": ["role": "user", "content": [["text": "second question"]]],
            ]),
        ])
        try writeLines(".codex/sessions/2026/01/01/fork-b.jsonl", [
            try jsonLine([
                "type": "session_meta",
                "payload": ["cwd": "/Users/dev/git/alpha", "source": "cli"],
            ]),
            try jsonLine([
                "type": "response_item", "timestamp": iso(at(120)),
                "payload": ["role": "user", "content": [["text": "normal question"]]],
            ]),
            try jsonLine([
                "type": "session_meta",
                "payload": ["cwd": "/Users/dev/git/beta", "source": ["subagent": "x"]],
            ]),
            try jsonLine([
                "type": "response_item", "timestamp": iso(at(130)),
                "payload": ["role": "user", "content": [["text": "later question"]]],
            ]),
        ])

        let result = try CodexReader().read(interval, context: context())
        let foundPrompts = prompts(result.evidence)
        XCTAssertEqual(foundPrompts.map(\.localDetail), ["normal question", "later question"])
        XCTAssertEqual(foundPrompts.map(\.project), ["Alpha", "Alpha"])
        let foundAgents = agents(result.evidence)
        XCTAssertEqual(foundAgents.count, 1)
        XCTAssertEqual(foundAgents.first?.project, "Alpha")
    }

    func testAntigravityHistoryUsesOnlyWorkspaceAndDisplay() throws {
        try writeLines(".gemini/antigravity/history.jsonl", [
            try jsonLine([
                "timestamp": millis(at(60)),
                "workspace": "/Users/dev/scratch-workspaces/neutral",
                "display": "paths /git/alpha/a.swift /git/alpha/b.swift /git/alpha/c.swift",
            ]),
            try jsonLine([
                "timestamp": millis(at(120)),
                "workspace": "/Users/dev/git/beta",
                "display": "beta prompt",
            ]),
        ])

        let result = try AntigravityReader().read(interval, context: context())
        let foundPrompts = prompts(result.evidence)
        XCTAssertEqual(foundPrompts.count, 2)
        XCTAssertNil(foundPrompts[0].project)
        XCTAssertEqual(foundPrompts[0].localDetail,
                       "paths /git/alpha/a.swift /git/alpha/b.swift /git/alpha/c.swift")
        XCTAssertEqual(foundPrompts[1].project, "Beta")
        XCTAssertEqual(foundPrompts[1].localDetail, "beta prompt")
    }

    func testClaudeAgentTempFoldersPromptsBecomeAgentActivity() throws {
        let lines = [
            try jsonLine([
                "type": "user", "uuid": "tmp1", "timestamp": iso(at(60)),
                "cwd": "/private/tmp/agent-run", "origin": ["kind": "human"],
                "message": ["role": "user", "content": "private tmp prompt"],
            ]),
            try jsonLine([
                "type": "user", "uuid": "tmp2", "timestamp": iso(at(370)),
                "cwd": "/tmp/agent-run", "origin": ["kind": "human"],
                "message": ["role": "user", "content": "tmp prompt"],
            ]),
            try jsonLine([
                "type": "user", "uuid": "tmp3", "timestamp": iso(at(430)),
                "cwd": "/var/folders/aa/bb/T/agent-run", "origin": ["kind": "human"],
                "message": ["role": "user", "content": "var folders prompt"],
            ]),
            try jsonLine([
                "type": "user", "uuid": "tmp4", "timestamp": iso(at(670)),
                "cwd": "/private/var/folders/aa/bb/T/agent-run", "origin": ["kind": "human"],
                "message": ["role": "user", "content": "private var folders prompt"],
            ]),
        ]
        try writeLines(".claude/projects/-private-tmp-agent-run/tmp.jsonl", lines)

        let result = try ClaudeReader().read(interval, context: context())
        XCTAssertTrue(prompts(result.evidence).isEmpty)
        let foundAgents = agents(result.evidence)
        XCTAssertEqual(foundAgents.map(\.start), [at(0), at(300), at(600)])
        XCTAssertTrue(foundAgents.allSatisfy { $0.project == nil && $0.localDetail == nil })
    }

    func testCodexAgentTempFolderPromptBecomesAgentActivity() throws {
        try writeLines(".codex/sessions/2026/01/01/temp.jsonl", [
            try jsonLine([
                "type": "session_meta",
                "payload": ["cwd": "/private/tmp/agent-run", "source": "cli"],
            ]),
            try jsonLine([
                "type": "response_item", "timestamp": iso(at(60)),
                "payload": ["role": "user", "content": [["text": "agent test prompt"]]],
            ]),
        ])

        let result = try CodexReader().read(interval, context: context())
        XCTAssertTrue(prompts(result.evidence).isEmpty)
        XCTAssertEqual(agents(result.evidence).map(\.start), [at(0)])
        XCTAssertNil(agents(result.evidence).first?.project)
        XCTAssertNil(agents(result.evidence).first?.localDetail)
    }

    func testOpenCodeAgentTempFolderPromptBecomesAgentActivity() throws {
        let sql = """
            CREATE TABLE session_v2 (id TEXT, directory TEXT, parent_id TEXT);
            CREATE TABLE session_message (id TEXT, session_id TEXT, time_created INTEGER, type TEXT, data TEXT);
            INSERT INTO session_v2 VALUES ('s1', '/var/folders/aa/bb/T/agent-run', NULL);
            INSERT INTO session_message VALUES ('m1', 's1', \(millis(at(60))), 'user', '{"role":"user"}');
            """
        try createDatabase(at: ".local/share/opencode/opencode.db", sql: sql)

        let result = try OpenCodeReader().read(interval, context: context())
        XCTAssertTrue(prompts(result.evidence).isEmpty)
        XCTAssertEqual(agents(result.evidence).map(\.start), [at(0)])
        XCTAssertNil(agents(result.evidence).first?.project)
    }

    func testCopilotAgentTempFoldersPromptsBecomeAgentActivity() throws {
        try write(".copilot/session-state/temp/workspace.yaml", "cwd: /private/tmp/agent-run\n")
        try writeLines(".copilot/session-state/temp/events.jsonl", [
            try jsonLine([
                "type": "user.message", "id": "temp1", "timestamp": iso(at(60)),
                "data": ["content": "agent test prompt"],
            ]),
        ])
        let hash = "temp-chat"
        try write("Library/Application Support/Code/User/workspaceStorage/\(hash)/workspace.json",
                  "{\"folder\":\"file:///tmp/agent-run\"}")
        let request = try jsonLine(["timestamp": millis(at(370))])
        try write("Library/Application Support/Code/User/workspaceStorage/\(hash)/chatSessions/chat.json",
                  "{\"requests\":[\(request)]}")

        let result = try CopilotReader().read(interval, context: context())
        XCTAssertTrue(prompts(result.evidence).isEmpty)
        let foundAgents = agents(result.evidence)
        XCTAssertEqual(foundAgents.count, 2)
        XCTAssertEqual(foundAgents.map(\.start), [at(0), at(300)])
        XCTAssertTrue(foundAgents.allSatisfy { $0.project == nil && $0.localDetail == nil })
    }

    func testAntigravityAgentTempFoldersPromptsBecomeAgentActivity() throws {
        let sql = """
            CREATE TABLE conversation_summaries (conversation_id TEXT, workspace_uris TEXT);
            INSERT INTO conversation_summaries VALUES ('conv1', '["file:///private/tmp/agent-run"]');
            """
        try createDatabase(at: ".gemini/antigravity/conversation_summaries.db", sql: sql)
        try writeLines(".gemini/antigravity/brain/conv1/.system_generated/logs/transcript.jsonl", [
            try jsonLine([
                "source": "USER_EXPLICIT", "created_at": iso(at(60)), "content": "agent test prompt",
            ]),
        ])
        try writeLines(".gemini/antigravity/history.jsonl", [
            try jsonLine([
                "timestamp": millis(at(370)),
                "workspace": "/var/folders/aa/bb/T/agent-run",
                "display": "agent history prompt",
                "id": "temp-history",
            ]),
        ])

        let result = try AntigravityReader().read(interval, context: context())
        XCTAssertTrue(prompts(result.evidence).isEmpty)
        let foundAgents = agents(result.evidence)
        XCTAssertEqual(foundAgents.count, 2)
        XCTAssertEqual(foundAgents.map(\.start), [at(0), at(300)])
        XCTAssertTrue(foundAgents.allSatisfy { $0.project == nil && $0.localDetail == nil })
    }

    // MARK: - Missing tools

    func testMissingToolsThrowNotInstalled() {
        let readers: [any EvidenceReader] = [
            ClaudeReader(), CodexReader(), OpenCodeReader(), CopilotReader(), AntigravityReader(),
        ]
        for reader in readers {
            XCTAssertThrowsError(try reader.read(interval, context: context())) { error in
                XCTAssertEqual(error as? ReaderError, .notInstalled(reader.name))
            }
        }
    }
}
