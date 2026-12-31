import Foundation
import HoursCore

/// Reads Codex CLI session transcripts from `~/.codex/sessions` and `~/.codex/archived_sessions`.
public struct CodexReader: EvidenceReader {
    public let name = "Codex"

    public init() {}

    public func read(_ interval: DateInterval, context: ReaderContext) throws -> ReaderResult {
        let root = context.home.appending(path: ".codex")
        guard FileManager.default.fileExists(atPath: root.path) else {
            throw ReaderError.notInstalled(name)
        }
        let parser = TimestampParser()
        var builder = EvidenceBuilder(tool: "codex", context: context, interval: interval)
        var warnings: [String] = []
        var damaged = 0
        var unreadable = 0
        var fileCount = 0

        var files: [URL] = []
        files += Files.recursiveFiles(in: root.appending(path: "sessions"), extension: "jsonl")
        for file in Files.children(of: root.appending(path: "archived_sessions"))
            where file.pathExtension == "jsonl" {
            files.append(file)
        }
        files = files.filter { Files.recent($0, from: interval.start) }.sorted { $0.path < $1.path }

        for file in files {
            fileCount += 1
            var mentions = MentionCounter(matcher: context.matcher)
            do {
                try JSONL.forEachLine(at: file) { mentions.add($0) }
            } catch {
                unreadable += 1
                continue
            }
            let resolver = SessionResolver(matcher: context.matcher, mentionProject: mentions.project)
            var cwd = ""
            var subagent = false
            var sessionMetaSeen = false

            do {
                try JSONL.forEachLine(at: file) { line in
                    if JSONL.isBlank(line) { return }
                    guard let object = JSONL.object(from: line) else {
                        damaged += 1
                        return
                    }
                    let type = object["type"] as? String ?? ""
                    let payload = object["payload"] as? [String: Any] ?? [:]
                    if type == "session_meta" {
                        if !sessionMetaSeen {
                            sessionMetaSeen = true
                            if let newCwd = payload["cwd"] as? String { cwd = newCwd }
                            subagent = payload["source"] as? [String: Any] != nil
                        }
                        return
                    }
                    if type == "turn_context" {
                        if let newCwd = payload["cwd"] as? String { cwd = newCwd }
                        return
                    }
                    guard type == "response_item" else { return }
                    guard let date = parser.date(from: object["timestamp"]) else { return }
                    let project = resolver.project(forFolder: cwd)
                    var text = ""
                    if (payload["role"] as? String) == "user",
                       let content = payload["content"] as? [[String: Any]] {
                        text = content.compactMap { $0["text"] as? String }.joined(separator: " ")
                    }
                    let trimmed = text.drop(while: { $0.isWhitespace })
                    let ignored = trimmed.hasPrefix("<") || trimmed.hasPrefix("# AGENTS.md")
                    if !text.isEmpty, !subagent, !ignored, !SessionFolders.isAgentTemp(cwd) {
                        let key = (payload["id"] as? String) ?? (object["id"] as? String)
                        builder.prompt(at: date, project: project, key: key, text: text)
                    } else {
                        builder.agent(at: date, project: project)
                    }
                }
            } catch {
                unreadable += 1
            }
        }

        if damaged > 0 { warnings.append("Codex: skipped \(damaged) damaged line(s)") }
        if unreadable > 0 { warnings.append("Codex: skipped \(unreadable) unreadable file(s)") }
        let evidence = builder.evidence
        return ReaderResult(evidence: evidence,
                            note: "\(fileCount) session files, \(evidence.count) events",
                            warnings: warnings)
    }
}
