import Foundation
import HoursCore
import SQLiteReader

/// Reads Antigravity app, IDE and `agy` history under `~/.gemini`.
public struct AntigravityReader: EvidenceReader {
    public let name = "Antigravity"

    public init() {}

    public func read(_ interval: DateInterval, context: ReaderContext) throws -> ReaderResult {
        let home = context.home
        let fm = FileManager.default
        let bases = ["antigravity", "antigravity-cli", "antigravity-ide"]
        let roots = bases.map { home.appending(path: ".gemini").appending(path: $0) }
        guard roots.contains(where: { fm.fileExists(atPath: $0.path) }) else {
            throw ReaderError.notInstalled(name)
        }

        let parser = TimestampParser()
        var builder = EvidenceBuilder(tool: "antigravity", context: context, interval: interval)
        var agyBuilder = EvidenceBuilder(tool: "agy", context: context, interval: interval)
        var warnings: [String] = []
        var damaged = 0
        var unreadable = 0
        var transcriptCount = 0

        for root in roots where fm.fileExists(atPath: root.path) {
            let spaces = summaries(in: root, warnings: &warnings)

            let brain = root.appending(path: "brain")
            for conversation in Files.children(of: brain) where Files.isDirectory(conversation) {
                let transcript = conversation.appending(path: ".system_generated/logs/transcript.jsonl")
                guard fm.fileExists(atPath: transcript.path),
                      Files.recent(transcript, from: interval.start) else { continue }
                transcriptCount += 1
                let conversationID = conversation.lastPathComponent
                let folder = spaces[conversationID].flatMap(Self.workspaceFolder)

                var mentions = MentionCounter(matcher: context.matcher)
                do {
                    try JSONL.forEachLine(at: transcript) { mentions.add($0) }
                } catch {
                    unreadable += 1
                    continue
                }
                let resolver = SessionResolver(matcher: context.matcher, mentionProject: mentions.project)
                do {
                    try JSONL.forEachLine(at: transcript) { line in
                        if JSONL.isBlank(line) { return }
                        guard let object = JSONL.object(from: line) else {
                            damaged += 1
                            return
                        }
                        guard (object["source"] as? String) == "USER_EXPLICIT" else { return }
                        guard let date = parser.date(from: object["created_at"]) else { return }
                        let project = resolver.project(forFolder: folder)
                        let text = Self.firstString(object, keys: ["content", "text", "message", "prompt"])
                        if folder.map(SessionFolders.isAgentTemp) ?? false {
                            builder.agent(at: date, project: project)
                        } else {
                            builder.prompt(at: date, project: project,
                                           key: object["id"] as? String, text: text)
                        }
                    }
                } catch {
                    unreadable += 1
                }
            }

            let history = root.appending(path: "history.jsonl")
            if fm.fileExists(atPath: history.path), Files.recent(history, from: interval.start) {
                do {
                    try JSONL.forEachLine(at: history) { line in
                        if JSONL.isBlank(line) { return }
                        guard let object = JSONL.object(from: line) else {
                            damaged += 1
                            return
                        }
                        guard let date = parser.date(from: object["timestamp"]) else { return }
                        let workspace = object["workspace"] as? String ?? ""
                        let project = context.matcher.project(forFolder: workspace)
                        let text = object["display"] as? String
                        if SessionFolders.isAgentTemp(workspace) {
                            agyBuilder.agent(at: date, project: project)
                        } else {
                            agyBuilder.prompt(at: date, project: project,
                                              key: object["id"] as? String, text: text)
                        }
                    }
                } catch {
                    unreadable += 1
                }
            }
        }

        if damaged > 0 { warnings.append("Antigravity: skipped \(damaged) damaged line(s)") }
        if unreadable > 0 { warnings.append("Antigravity: skipped \(unreadable) unreadable file(s)") }
        let evidence = EvidenceBuilder.sorted(builder.evidence + agyBuilder.evidence)
        return ReaderResult(evidence: evidence,
                            note: "\(transcriptCount) transcripts, \(evidence.count) events",
                            warnings: warnings)
    }

    private func summaries(in root: URL, warnings: inout [String]) -> [String: String] {
        let db = root.appending(path: "conversation_summaries.db")
        guard FileManager.default.fileExists(atPath: db.path) else { return [:] }
        do {
            let store = try SQLiteReader(path: db, opening: .snapshot)
            guard store.tables().contains("conversation_summaries") else { return [:] }
            var result: [String: String] = [:]
            try store.query("SELECT conversation_id, workspace_uris FROM conversation_summaries") { row in
                let id = row["conversation_id"].decodedString ?? ""
                guard !id.isEmpty else { return }
                result[id] = row["workspace_uris"].decodedString ?? ""
            }
            return result
        } catch {
            warnings.append("Antigravity: skipped unreadable summaries database")
            return [:]
        }
    }

    private static func workspaceFolder(from uris: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: #"file://([^"]+)"#) else { return nil }
        let full = NSRange(uris.startIndex..., in: uris)
        guard let match = regex.firstMatch(in: uris, range: full),
              let range = Range(match.range(at: 1), in: uris) else { return nil }
        let raw = String(uris[range])
        return raw.removingPercentEncoding ?? raw
    }

    private static func firstString(_ object: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = object[key] as? String, !value.isEmpty { return value }
        }
        return nil
    }
}
