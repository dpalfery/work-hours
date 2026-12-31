import Foundation
import HoursCore

/// Reads Copilot CLI session state and VS Code, VS Code Insiders and Cursor chat sessions.
public struct CopilotReader: EvidenceReader {
    public let name = "Copilot"

    public init() {}

    public func read(_ interval: DateInterval, context: ReaderContext) throws -> ReaderResult {
        let home = context.home
        let fm = FileManager.default
        let cliRoot = home.appending(path: ".copilot")
        let appSupport = home.appending(path: "Library/Application Support")
        let apps = ["Code", "Code - Insiders", "Cursor"]
        let installed = fm.fileExists(atPath: cliRoot.path)
            || apps.contains { fm.fileExists(atPath: appSupport.appending(path: $0).path) }
        guard installed else { throw ReaderError.notInstalled(name) }

        let parser = TimestampParser()
        var cliBuilder = EvidenceBuilder(tool: "copilot", context: context, interval: interval)
        var vscodeBuilder = EvidenceBuilder(tool: "vscode", context: context, interval: interval)
        var warnings: [String] = []
        var damaged = 0
        var unreadable = 0

        // Copilot CLI and app session state.
        let sessionState = cliRoot.appending(path: "session-state")
        var cliFiles: [URL] = []
        for folder in Files.children(of: sessionState) where Files.isDirectory(folder) {
            let events = folder.appending(path: "events.jsonl")
            if fm.fileExists(atPath: events.path), Files.recent(events, from: interval.start) {
                cliFiles.append(events)
            }
        }
        cliFiles.sort { $0.path < $1.path }

        for file in cliFiles {
            var cwd = ""
            let workspace = file.deletingLastPathComponent().appending(path: "workspace.yaml")
            if let text = Files.readText(workspace), let parsed = Self.workspaceCwd(text) {
                cwd = parsed
            }
            var mentions = MentionCounter(matcher: context.matcher)
            do {
                try JSONL.forEachLine(at: file) { mentions.add($0) }
            } catch {
                unreadable += 1
                continue
            }
            let resolver = SessionResolver(matcher: context.matcher, mentionProject: mentions.project)
            do {
                try JSONL.forEachLine(at: file) { line in
                    if JSONL.isBlank(line) { return }
                    guard let object = JSONL.object(from: line) else {
                        damaged += 1
                        return
                    }
                    guard (object["type"] as? String) == "user.message" else { return }
                    guard let date = parser.date(from: object["timestamp"]) else { return }
                    let project = resolver.project(forFolder: cwd)
                    let data = object["data"] as? [String: Any]
                    let text = (data?["content"] as? String) ?? (object["content"] as? String)
                    if SessionFolders.isAgentTemp(cwd) {
                        cliBuilder.agent(at: date, project: project)
                    } else {
                        cliBuilder.prompt(at: date, project: project,
                                          key: object["id"] as? String, text: text)
                    }
                }
            } catch {
                unreadable += 1
            }
        }

        // VS Code, VS Code Insiders and Cursor chat sessions.
        if let timestampRegex = try? NSRegularExpression(pattern: #""timestamp"\s*:\s*(1[6-9]\d{11})\b"#) {
            for app in apps {
                let storage = appSupport.appending(path: app).appending(path: "User/workspaceStorage")
                for workspaceFolder in Files.children(of: storage) where Files.isDirectory(workspaceFolder) {
                    let chatFolder = workspaceFolder.appending(path: "chatSessions")
                    var chatFiles = Files.children(of: chatFolder).filter {
                        Files.isRegularFile($0) && $0.lastPathComponent.contains(".json")
                    }
                    chatFiles = chatFiles.filter { Files.recent($0, from: interval.start) }
                    chatFiles.sort { $0.path < $1.path }

                    for file in chatFiles {
                        guard let text = Files.readText(file) else {
                            unreadable += 1
                            continue
                        }
                        var mentions = MentionCounter(matcher: context.matcher)
                        mentions.add(text)
                        var folderPath: String?
                        var workspaceRaw = ""
                        let workspace = workspaceFolder.appending(path: "workspace.json")
                        if let content = Files.readText(workspace) {
                            workspaceRaw = content
                            if let object = JSONL.object(from: content),
                               let folder = object["folder"] as? String {
                                folderPath = Self.path(fromFolderValue: folder)
                            }
                        }
                        let project = folderPath.flatMap { context.matcher.project(forFolder: $0) }
                            ?? context.matcher.project(in: workspaceRaw)
                            ?? mentions.project

                        let normalized = text.replacingOccurrences(of: "\\/", with: "/")
                        let full = NSRange(normalized.startIndex..., in: normalized)
                        var timestamps = Set<Int64>()
                        timestampRegex.enumerateMatches(in: normalized, range: full) { match, _, _ in
                            guard let match, let range = Range(match.range(at: 1), in: normalized) else { return }
                            if let ms = Int64(normalized[range]) { timestamps.insert(ms) }
                        }
                        let isTemp = folderPath.map(SessionFolders.isAgentTemp) ?? false
                        for ms in timestamps.sorted() {
                            let date = Date(timeIntervalSince1970: Double(ms) / 1000)
                            if isTemp {
                                vscodeBuilder.agent(at: date, project: project)
                            } else {
                                vscodeBuilder.prompt(at: date, project: project, key: nil, text: nil)
                            }
                        }
                    }
                }
            }
        }

        if damaged > 0 { warnings.append("Copilot: skipped \(damaged) damaged line(s)") }
        if unreadable > 0 { warnings.append("Copilot: skipped \(unreadable) unreadable file(s)") }
        let evidence = EvidenceBuilder.sorted(cliBuilder.evidence + vscodeBuilder.evidence)
        return ReaderResult(evidence: evidence, note: "\(evidence.count) prompts", warnings: warnings)
    }

    private static func workspaceCwd(_ text: String) -> String? {
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("cwd:") else { continue }
            var value = trimmed.dropFirst(4).trimmingCharacters(in: .whitespaces)
            if value.count >= 2,
               (value.hasPrefix("\"") && value.hasSuffix("\"")
                || value.hasPrefix("'") && value.hasSuffix("'")) {
                value = String(value.dropFirst().dropLast())
            }
            return value
        }
        return nil
    }

    private static func path(fromFolderValue value: String) -> String {
        if value.hasPrefix("file://") {
            let raw = String(value.dropFirst("file://".count))
            return raw.removingPercentEncoding ?? raw
        }
        return value.removingPercentEncoding ?? value
    }
}
