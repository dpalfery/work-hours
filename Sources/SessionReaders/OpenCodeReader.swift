import Foundation
import HoursCore
import SQLiteReader

/// Reads the OpenCode SQLite store at `~/.local/share/opencode/opencode.db`.
public struct OpenCodeReader: EvidenceReader {
    public let name = "OpenCode"

    public init() {}

    private struct Row {
        let session: String
        let id: String
        let date: Date
        let directory: String
        let parent: String
        let isUser: Bool
        let mentionText: String
    }

    public func read(_ interval: DateInterval, context: ReaderContext) throws -> ReaderResult {
        let dbURL = context.home.appending(path: ".local/share/opencode/opencode.db")
        guard FileManager.default.fileExists(atPath: dbURL.path) else {
            throw ReaderError.notInstalled(name)
        }

        let store: SQLiteReader
        do {
            store = try SQLiteReader(path: dbURL, opening: .snapshot)
        } catch {
            switch error {
            case SQLiteReaderError.notFound:
                throw ReaderError.notInstalled(name)
            case SQLiteReaderError.permissionDenied:
                throw ReaderError.needsFullDiskAccess(name)
            case SQLiteReaderError.unreadable:
                return ReaderResult(evidence: [], note: "OpenCode database could not be read",
                                    warnings: ["OpenCode: skipped unreadable database"])
            }
        }

        let tables = store.tables()
        let lower = Int64((interval.start.timeIntervalSince1970 * 1000).rounded(.down))
        var warnings: [String] = []
        var rows: [Row] = []

        // Newer OpenCode: session_v2 with session_message.
        if tables.contains("session_v2"), tables.contains("session_message") {
            let messageColumns = store.columns(of: "session_message")
            let sessionColumns = store.columns(of: "session_v2")
            let requiredMessage: Set<String> = ["ID", "SESSION_ID", "TIME_CREATED", "TYPE"]
            let requiredSession: Set<String> = ["ID", "DIRECTORY", "PARENT_ID"]
            if requiredMessage.isSubset(of: messageColumns), requiredSession.isSubset(of: sessionColumns) {
                let hasData = messageColumns.contains("DATA")
                let select = """
                    SELECT s.id AS session_id, m.id AS message_id, m.time_created AS time_created,
                           s.directory AS directory, s.parent_id AS parent_id, m.type AS kind
                    \(hasData ? ", m.data AS data" : "")
                    FROM session_message m JOIN session_v2 s ON s.id = m.session_id
                    WHERE m.time_created >= ? AND m.type IN ('user', 'assistant')
                    """
                do {
                    try store.query(select, [.integer(lower)]) { row in
                        guard let ms = row["time_created"].int else { return }
                        let date = Date(timeIntervalSince1970: Double(ms) / 1000)
                        guard date >= interval.start, date < interval.end else { return }
                        let kind = row["kind"].string ?? ""
                        rows.append(Row(
                            session: row["session_id"].decodedString ?? "",
                            id: row["message_id"].decodedString ?? "",
                            date: date,
                            directory: row["directory"].decodedString ?? "",
                            parent: row["parent_id"].nonEmptyString ?? "",
                            isUser: kind == "user",
                            mentionText: row["data"].decodedString ?? ""
                        ))
                    }
                } catch {
                    warnings.append("OpenCode: skipped a session table that could not be read")
                }
            } else {
                warnings.append("OpenCode: skipped changed session tables")
            }
        }

        // Older OpenCode: session with message.
        if tables.contains("message"), tables.contains("session") {
            let messageColumns = store.columns(of: "message")
            let sessionColumns = store.columns(of: "session")
            let requiredMessage: Set<String> = ["ID", "SESSION_ID", "TIME_CREATED", "DATA"]
            let requiredSession: Set<String> = ["ID", "DIRECTORY", "PARENT_ID"]
            if requiredMessage.isSubset(of: messageColumns), requiredSession.isSubset(of: sessionColumns) {
                let select = """
                    SELECT s.id AS session_id, m.id AS message_id, m.time_created AS time_created,
                           s.directory AS directory, s.parent_id AS parent_id, m.data AS data
                    FROM message m JOIN session s ON s.id = m.session_id
                    WHERE m.time_created >= ?
                    """
                do {
                    try store.query(select, [.integer(lower)]) { row in
                        guard let ms = row["time_created"].int else { return }
                        let date = Date(timeIntervalSince1970: Double(ms) / 1000)
                        guard date >= interval.start, date < interval.end else { return }
                        let data = row["data"].decodedString ?? ""
                        rows.append(Row(
                            session: row["session_id"].decodedString ?? "",
                            id: row["message_id"].decodedString ?? "",
                            date: date,
                            directory: row["directory"].decodedString ?? "",
                            parent: row["parent_id"].nonEmptyString ?? "",
                            isUser: Self.role(in: data) == "user",
                            mentionText: data
                        ))
                    }
                } catch {
                    warnings.append("OpenCode: skipped a session table that could not be read")
                }
            } else {
                warnings.append("OpenCode: skipped changed session tables")
            }
        }

        rows.sort {
            if $0.date != $1.date { return $0.date < $1.date }
            return $0.id < $1.id
        }

        var counters: [String: MentionCounter] = [:]
        for row in rows {
            var counter = counters[row.session] ?? MentionCounter(matcher: context.matcher)
            counter.add(row.mentionText)
            counters[row.session] = counter
        }
        var mentionProjects: [String: String] = [:]
        for (session, counter) in counters {
            if let project = counter.project { mentionProjects[session] = project }
        }

        var builder = EvidenceBuilder(tool: "opencode", context: context, interval: interval)
        for row in rows {
            let resolver = SessionResolver(matcher: context.matcher,
                                           mentionProject: mentionProjects[row.session])
            let project = resolver.project(forFolder: row.directory)
            if row.isUser, row.parent.isEmpty, !SessionFolders.isAgentTemp(row.directory) {
                builder.prompt(at: row.date, project: project, key: row.id, text: nil)
            } else {
                builder.agent(at: row.date, project: project)
            }
        }

        let evidence = builder.evidence
        return ReaderResult(evidence: evidence, note: "\(rows.count) messages", warnings: warnings)
    }

    private static func role(in data: String) -> String? {
        if let object = JSONL.object(from: data), let role = object["role"] as? String { return role }
        let compact = data.replacingOccurrences(of: " ", with: "")
        if compact.contains("\"role\":\"user\"") { return "user" }
        if compact.contains("\"role\":\"assistant\"") { return "assistant" }
        return nil
    }
}
