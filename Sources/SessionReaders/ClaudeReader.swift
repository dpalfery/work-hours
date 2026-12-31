import Foundation
import HoursCore

/// Reads Claude Code session transcripts from `~/.claude/projects`.
public struct ClaudeReader: EvidenceReader {
    public let name = "Claude"

    public init() {}

    public func read(_ interval: DateInterval, context: ReaderContext) throws -> ReaderResult {
        let root = context.home.appending(path: ".claude")
        guard FileManager.default.fileExists(atPath: root.path) else {
            throw ReaderError.notInstalled(name)
        }
        let parser = TimestampParser()
        var builder = EvidenceBuilder(tool: "claude", context: context, interval: interval)
        var warnings: [String] = []
        var damaged = 0
        var unreadable = 0
        var fileCount = 0

        let projects = root.appending(path: "projects")
        var files: [URL] = []
        for folder in Files.children(of: projects) where Files.isDirectory(folder) {
            for file in Files.children(of: folder) where file.pathExtension == "jsonl" {
                if Files.recent(file, from: interval.start) { files.append(file) }
            }
        }
        files.sort { $0.path < $1.path }

        for file in files {
            fileCount += 1
            do {
                try Bytes.withMappedFile(at: file) { buffer in
                    let hasOrigin = ClaudeLineParser.hasOrigin(in: buffer)
                    var folderProjects: [String: String] = [:]
                    var unresolvedFolders = Set<String>()
                    var mentionComputed = false
                    var mentionProject: String?

                    func mentionProjectValue() -> String? {
                        if !mentionComputed {
                            mentionComputed = true
                            var counter = MentionCounter(matcher: context.matcher)
                            Bytes.forEachLine(in: buffer) { line in
                                counter.add(line.string)
                            }
                            mentionProject = counter.project
                        }
                        return mentionProject
                    }

                    Bytes.forEachLine(in: buffer) { line in
                        if line.isBlank { return }
                        guard let fields = ClaudeLineParser.parse(line) else {
                            damaged += 1
                            return
                        }
                        guard fields.kind == .user || fields.kind == .assistant else { return }
                        guard let timestamp = fields.timestamp,
                              let date = parser.date(fromISO: timestamp) else { return }
                        let cwd = fields.cwd ?? ""
                        let project: String?
                        if let cached = folderProjects[cwd] {
                            project = cached
                        } else if unresolvedFolders.contains(cwd) {
                            project = mentionProjectValue()
                        } else if !cwd.isEmpty, let resolved = context.matcher.project(forFolder: cwd) {
                            folderProjects[cwd] = resolved
                            project = resolved
                        } else {
                            unresolvedFolders.insert(cwd)
                            project = mentionProjectValue()
                        }

                        var typed = false
                        var detail: String?
                        if fields.kind == .user, !fields.isSidechain, !fields.isMeta {
                            if hasOrigin {
                                let kind = fields.hasOriginKey
                                    ? fields.originRange.flatMap { ClaudeLineParser.originKind(base: line.base, range: $0) }
                                    : nil
                                typed = kind == "human"
                                if typed {
                                    detail = ClaudeLineParser.messageText(base: line.base, range: fields.messageRange)
                                    // Claude's own timers are also marked "human".
                                    if detail?.hasPrefix("<wake") == true { typed = false }
                                }
                            } else if let text = ClaudeLineParser.messageText(base: line.base, range: fields.messageRange),
                                      !text.isEmpty,
                                      !text.drop(while: { $0.isWhitespace }).hasPrefix("<") {
                                typed = true
                                detail = text
                            }
                        }
                        if typed, !SessionFolders.isAgentTemp(cwd) {
                            builder.prompt(at: date, project: project, key: fields.uuid, text: detail)
                        } else {
                            builder.agent(at: date, project: project)
                        }
                    }
                }
            } catch {
                unreadable += 1
            }
        }

        if damaged > 0 { warnings.append("Claude: skipped \(damaged) damaged line(s)") }
        if unreadable > 0 { warnings.append("Claude: skipped \(unreadable) unreadable file(s)") }
        let evidence = builder.evidence
        return ReaderResult(evidence: evidence,
                            note: "\(fileCount) session files, \(evidence.count) events",
                            warnings: warnings)
    }
}
