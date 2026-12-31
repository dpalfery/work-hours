import Darwin
import Foundation
import HoursCore

/// Reads changed documents in configured folders.
public struct DocumentReader: EvidenceReader {
    public let name: String
    private let source: DocumentSource

    public init(source: DocumentSource) {
        self.name = source.name
        self.source = source
    }

    private static let officeExtensions: Set<String> = ["docx", "xlsx", "xlsm", "pptx"]

    /// What to do with one changed file.
    enum Decision: Equatable {
        case edit
        case shared
        case exclude
    }

    public func read(_ interval: DateInterval, context: ReaderContext) throws -> ReaderResult {
        var outcome = Outcome()
        if context.me.isEmpty {
            outcome.warnings.append("Add your name in Settings so your commits count")
        }
        let pattern = PathPattern(source.path)
        guard pattern.isValid else {
            outcome.warnings.append("The path for \(name) is not valid.")
            return ReaderResult(evidence: [], note: "0 files; 0 last edited by teammates and left out",
                                warnings: outcome.warnings, stats: SourceRunStats())
        }
        let bases = pattern.matchDirectories(in: context.home)
        let types = Set(source.types.map { $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")) })
        let skipFolders = Set(source.skipFolders.map { $0.lowercased() })
        let sharedFolders = Set(source.sharedFolders.map { $0.lowercased() })
        var seenFiles = Set<String>()
        for base in bases.sorted(by: { $0.url.path < $1.url.path }) {
            walk(directory: base.url, base: base, relative: "", interval: interval, context: context,
                 types: types, skipFolders: skipFolders, sharedFolders: sharedFolders,
                 seenFiles: &seenFiles, outcome: &outcome)
        }
        var skipped = Array(Set(outcome.warnings)).sorted()
        if outcome.skipped > 0 {
            skipped.append("\(outcome.skipped) last edited by teammates")
        }
        return ReaderResult(
            evidence: outcome.evidence,
            note: "\(outcome.evidence.count) files; \(outcome.skipped) last edited by teammates and left out",
            warnings: outcome.warnings,
            stats: SourceRunStats(filesMatched: outcome.evidence.count + outcome.skipped,
                                  timedEntries: outcome.evidence.count, skipped: skipped)
        )
    }

    private struct Outcome {
        var evidence: [Evidence] = []
        var skipped = 0
        var warnings: [String] = []
    }

    private func walk(directory: URL, base: PathPattern.Match, relative: String, interval: DateInterval,
                      context: ReaderContext, types: Set<String>, skipFolders: Set<String>,
                      sharedFolders: Set<String>, seenFiles: inout Set<String>, outcome: inout Outcome) {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted()
        } catch {
            outcome.warnings.append("Skipped an unreadable folder.")
            return
        }

        for name in names {
            let child = directory.appending(path: name)
            let childRelative = relative.isEmpty ? name : relative + "/" + name

            var info = stat()
            guard lstat(child.path, &info) == 0 else {
                outcome.warnings.append("Skipped an unreadable file or folder.")
                continue
            }

            let type = info.st_mode & S_IFMT
            if type == S_IFLNK { continue }

            if type == S_IFDIR {
                guard !skipFolders.contains(name.lowercased()) else { continue }
                walk(directory: child, base: base, relative: childRelative, interval: interval, context: context,
                     types: types, skipFolders: skipFolders, sharedFolders: sharedFolders,
                     seenFiles: &seenFiles, outcome: &outcome)
                continue
            }
            guard type == S_IFREG else { continue }

            let lower = name.lowercased()
            guard !lower.hasPrefix("~$") else { continue }
            let fileType = child.pathExtension.lowercased()
            let isOffice = Self.officeExtensions.contains(fileType)
            guard types.contains(fileType) else { continue }

            let seconds = info.st_mtimespec.tv_sec
            let date = Date(timeIntervalSince1970: TimeInterval(seconds)
                + TimeInterval(info.st_mtimespec.tv_nsec) / 1_000_000_000)
            guard interval.contains(date) else { continue }

            let normalizedPath = child.standardizedFileURL.path
            guard seenFiles.insert(normalizedPath).inserted else { continue }

            let isDataless = Self.isDataless(info.st_flags)
            let author = isOffice && !isDataless ? Self.lastModifiedBy(in: child) : nil
            let inShared = childRelative.split(separator: "/").contains {
                sharedFolders.contains($0.lowercased())
            }

            let decision = Self.decide(isOffice: isOffice, inSharedFolder: inShared, isDataless: isDataless,
                                       author: author, isMe: context.isMe)
            switch decision {
            case .exclude:
                outcome.skipped += 1
            case .edit, .shared:
                let kind: Evidence.Kind = decision == .edit ? .fileEdit : .fileShared
                // Files of the same name in two project folders are different files.
                let path = "/" + (base.projectFolder.map { $0 + "/" } ?? "") + childRelative
                // One ID whatever the kind: a file can be downloaded on one Mac and not on the other.
                let id = Evidence.id(.fileEdit, path, String(seconds))
                outcome.evidence.append(Evidence(
                    id: id,
                    kind: kind,
                    start: date,
                    project: context.matcher.project(in: path) ?? context.matcher.project(for: base),
                    machine: context.machine,
                    localDetail: name
                ))
            }
        }
    }

    static func isDataless(_ flags: UInt32) -> Bool {
        flags & UInt32(SF_DATALESS) != 0
    }

    /// Decides whether a changed file is the user's edit, a share, or someone else's edit.
    static func decide(isOffice: Bool, inSharedFolder: Bool, isDataless: Bool,
                       author: String?, isMe: (String) -> Bool) -> Decision {
        if isOffice {
            // Not downloaded, so the author cannot be read without fetching it.
            if isDataless { return .shared }
            let name = (author ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty || name.caseInsensitiveCompare("Un-named") == .orderedSame
                || name.caseInsensitiveCompare("python-docx") == .orderedSame {
                return .shared
            }
            return isMe(name) ? .edit : .exclude
        }
        return inSharedFolder ? .shared : .edit
    }

    /// Reads `cp:lastModifiedBy` from a ZIP archive's `docProps/core.xml` without unpacking it.
    static func lastModifiedBy(in url: URL) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", url.path, "docProps/core.xml"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        do {
            try process.run()
        } catch {
            return nil
        }

        if finished.wait(timeout: .now() + .seconds(10)) == .timedOut {
            process.terminate()
            if finished.wait(timeout: .now() + .seconds(1)) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = finished.wait(timeout: .now() + .seconds(1))
            }
        }
        guard !process.isRunning else { return nil }

        let data = output.fileHandleForReading.readDataToEndOfFile()
        guard process.terminationStatus == 0, !data.isEmpty,
              let xml = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        else { return nil }
        return lastModifiedBy(inXML: xml)
    }

    static func lastModifiedBy(inXML xml: String) -> String? {
        guard let open = xml.range(of: "<cp:lastModifiedBy>"),
              let close = xml.range(of: "</cp:lastModifiedBy>", range: open.upperBound..<xml.endIndex)
        else { return nil }
        return decodeEntities(String(xml[open.upperBound..<close.lowerBound]))
    }

    private static func decodeEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
