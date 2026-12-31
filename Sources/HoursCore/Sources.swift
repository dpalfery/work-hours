import Foundation

/// Working hours that unexplained time at a Mac asks about. Synced like rules so both Macs agree.
public struct Workday: Codable, Sendable, Hashable {
    public var days: [Weekday]
    public var from: String
    public var to: String

    public static let `default` = Workday()

    public init(days: [Weekday] = Weekday.workdays, from: String = "08:00", to: String = "18:00") {
        self.days = days
        self.from = from
        self.to = to
    }

    public init(window: Rule.Window) {
        self.init(days: window.days, from: window.from ?? "08:00", to: window.to ?? "18:00")
    }

    public var window: Rule.Window {
        Rule.Window(days: days, from: from, to: to)
    }

    private enum CodingKeys: String, CodingKey {
        case days, from, to
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        days = try container.decodeIfPresent([Weekday].self, forKey: .days) ?? Weekday.workdays
        from = try container.decodeIfPresent(String.self, forKey: .from) ?? "08:00"
        to = try container.decodeIfPresent(String.self, forKey: .to) ?? "18:00"
    }
}

/// A folder of call transcripts, matched by a plain path pattern.
public struct TranscriptSource: Codable, Sendable, Equatable {
    public var name: String
    public var path: String
    public var dateField: String
    public var titleField: String
    public var idField: String

    public init(name: String, path: String, dateField: String = "date",
                titleField: String = "title", idField: String = "granola_id") {
        self.name = name
        self.path = path
        self.dateField = dateField
        self.titleField = titleField
        self.idField = idField
    }

    private enum CodingKeys: String, CodingKey {
        case name, path, dateField, titleField, idField
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
        dateField = try container.decodeIfPresent(String.self, forKey: .dateField) ?? "date"
        titleField = try container.decodeIfPresent(String.self, forKey: .titleField) ?? "title"
        idField = try container.decodeIfPresent(String.self, forKey: .idField) ?? "granola_id"
    }
}

public enum TimelineCount: String, Codable, Sendable, CaseIterable {
    /// Time the user spent, as in a journal.
    case attended
    /// A list of meetings not proof of attendance, as in a morning brief.
    case planned
}

/// A daily note with a timed section, such as a journal or a morning brief.
public struct TimelineSource: Codable, Sendable, Equatable {
    public static let defaultProjectFields = ["Project", "Topic"]
    public static let defaultMeetingWords = [
        "meeting", "stand up", "standup", "stand-up", "session", "discussion", "sync", "call", "review",
    ]
    public static let defaultNoteWords = ["focus", "chat", "conversation", "email", "e-mail"]

    public var name: String
    public var path: String
    public var heading: String
    public var counts: TimelineCount
    public var projectFields: [String]
    public var meetingWords: [String]
    public var noteWords: [String]
    public var skipWords: [String]
    public var dateField: String

    public init(name: String, path: String, heading: String,
                counts: TimelineCount = .attended,
                projectFields: [String] = TimelineSource.defaultProjectFields,
                meetingWords: [String] = TimelineSource.defaultMeetingWords,
                noteWords: [String] = TimelineSource.defaultNoteWords,
                skipWords: [String] = [], dateField: String = "date") {
        self.name = name
        self.path = path
        self.heading = heading
        self.counts = counts
        self.projectFields = projectFields
        self.meetingWords = meetingWords
        self.noteWords = noteWords
        self.skipWords = skipWords
        self.dateField = dateField
    }

    private enum CodingKeys: String, CodingKey {
        case name, path, heading, counts, projectFields, meetingWords, noteWords, skipWords, dateField
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
        heading = try container.decodeIfPresent(String.self, forKey: .heading) ?? ""
        counts = try container.decodeIfPresent(TimelineCount.self, forKey: .counts) ?? .attended
        projectFields = try container.decodeIfPresent([String].self, forKey: .projectFields)
            ?? TimelineSource.defaultProjectFields
        meetingWords = try container.decodeIfPresent([String].self, forKey: .meetingWords)
            ?? TimelineSource.defaultMeetingWords
        noteWords = try container.decodeIfPresent([String].self, forKey: .noteWords)
            ?? TimelineSource.defaultNoteWords
        skipWords = try container.decodeIfPresent([String].self, forKey: .skipWords) ?? []
        dateField = try container.decodeIfPresent(String.self, forKey: .dateField) ?? "date"
    }
}

/// Folders of documents to watch for edits.
public struct DocumentSource: Codable, Sendable, Equatable {
    public static let defaultTypes = [
        "docx", "xlsx", "xlsm", "pptx", "md", "html", "pdf", "vsdx", "drawio",
    ]
    public static let defaultSkipFolders = [
        "node_modules", ".git", ".obsidian", ".smart-env", "tools", "recordings",
    ]

    public var name: String
    public var path: String
    public var types: [String]
    public var skipFolders: [String]
    public var sharedFolders: [String]

    public init(name: String, path: String,
                types: [String] = DocumentSource.defaultTypes,
                skipFolders: [String] = DocumentSource.defaultSkipFolders,
                sharedFolders: [String] = []) {
        self.name = name
        self.path = path
        self.types = types
        self.skipFolders = skipFolders
        self.sharedFolders = sharedFolders
    }

    private enum CodingKeys: String, CodingKey {
        case name, path, types, skipFolders, sharedFolders
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        path = try container.decodeIfPresent(String.self, forKey: .path) ?? ""
        types = try container.decodeIfPresent([String].self, forKey: .types) ?? DocumentSource.defaultTypes
        skipFolders = try container.decodeIfPresent([String].self, forKey: .skipFolders)
            ?? DocumentSource.defaultSkipFolders
        sharedFolders = try container.decodeIfPresent([String].self, forKey: .sharedFolders) ?? []
    }
}

/// The `sources` part of a setup file. Missing parts are left as they are on import.
public struct SourcesConfig: Codable, Sendable, Equatable {
    public static let defaultCodeFolders = ["~/git", "~/git/personal", "~/Code"]

    public var off: [String]?
    public var codeFolders: [String]?
    public var workday: Workday?
    public var transcripts: [TranscriptSource]?
    public var timelines: [TimelineSource]?
    public var documents: [DocumentSource]?

    public init(off: [String]? = nil, codeFolders: [String]? = nil, workday: Workday? = nil,
                transcripts: [TranscriptSource]? = nil, timelines: [TimelineSource]? = nil,
                documents: [DocumentSource]? = nil) {
        self.off = off
        self.codeFolders = codeFolders
        self.workday = workday
        self.transcripts = transcripts
        self.timelines = timelines
        self.documents = documents
    }

    public var offList: [String] { off ?? [] }
    public var codeFolderList: [String] { codeFolders ?? Self.defaultCodeFolders }
    public var transcriptList: [TranscriptSource] { transcripts ?? [] }
    public var timelineList: [TimelineSource] { timelines ?? [] }
    public var documentList: [DocumentSource] { documents ?? [] }
    public var workdayValue: Workday { workday ?? .default }

    /// Keeps each part that `incoming` leaves out.
    public func merging(_ incoming: SourcesConfig) -> SourcesConfig {
        SourcesConfig(
            off: incoming.off ?? off,
            codeFolders: incoming.codeFolders ?? codeFolders,
            workday: incoming.workday ?? workday,
            transcripts: incoming.transcripts ?? transcripts,
            timelines: incoming.timelines ?? timelines,
            documents: incoming.documents ?? documents
        )
    }

    /// The per-Mac parts only, without the synced workday.
    public var perMac: SourcesConfig {
        SourcesConfig(off: off, codeFolders: codeFolders, workday: nil,
                      transcripts: transcripts, timelines: timelines, documents: documents)
    }

    /// Without names in `off` that belong to no source any more.
    public var withoutUnknownOff: SourcesConfig {
        var copy = self
        let known = Set(SourceNames.builtIn + configuredNames())
        copy.off = off?.filter(known.contains)
        return copy
    }

    /// All reader names the configuration defines, for `off` validation.
    public func configuredNames() -> [String] {
        transcriptList.map(\.name) + timelineList.map(\.name) + documentList.map(\.name)
    }
}

public enum SourceNames {
    /// Names of the built-in readers, which `off` can also turn off.
    public static let builtIn = [
        "git", "Mac usage", "Browser history", "Claude", "Codex", "OpenCode", "Antigravity", "Copilot",
    ]
}

/// Lists problems and warnings in a `sources` section in plain English.
public enum SourcesValidation {
    public static func problems(in sources: SourcesConfig) -> [String] {
        var problems: [String] = []
        let known = Set(SourceNames.builtIn + sources.configuredNames())
        for name in sources.offList where !known.contains(name) {
            problems.append("Unknown reader turned off: \(name)")
        }
        for name in sources.codeFolderList {
            if let problem = PathPattern.problem(in: name) {
                problems.append("Code folder \"\(name)\": \(problem)")
            }
        }
        if let workday = sources.workday {
            if workday.days.isEmpty { problems.append("Working hours have no days selected.") }
            let from = minutes(workday.from)
            let to = minutes(workday.to)
            if from == nil { problems.append("Bad working hours from time: \(workday.from)") }
            if to == nil { problems.append("Bad working hours to time: \(workday.to)") }
            if let from, let to, from >= to {
                problems.append("Working hours from time must be before to time.")
            }
        }
        var names = Set<String>()
        func checkName(_ name: String, kind: String) {
            if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                problems.append("A \(kind) source needs a name.")
            } else if SourceNames.builtIn.contains(name) {
                problems.append("\(name) is the name of a built-in source. Choose another name.")
            } else if !names.insert(name).inserted {
                problems.append("Duplicate source name: \(name)")
            }
        }
        for source in sources.transcriptList {
            checkName(source.name, kind: "transcript")
            checkPath(source.path, label: source.name.isEmpty ? "A transcript source" : "Transcript source \(source.name)",
                      problems: &problems)
            if source.dateField.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                problems.append("Transcript source \(source.name) has an empty date field.")
            }
        }
        for source in sources.timelineList {
            checkName(source.name, kind: "timeline")
            checkPath(source.path, label: source.name.isEmpty ? "A timeline source" : "Timeline source \(source.name)",
                      problems: &problems)
            if source.heading.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                problems.append("Timeline source \(source.name) has an empty heading.")
            }
        }
        for source in sources.documentList {
            checkName(source.name, kind: "document")
            checkPath(source.path, label: source.name.isEmpty ? "A document source" : "Document source \(source.name)",
                      problems: &problems)
        }
        return problems
    }

    /// Folders that do not exist on this Mac are warnings, because a file may be meant for another Mac.
    public static func warnings(in sources: SourcesConfig, home: URL) -> [String] {
        var warnings: [String] = []
        func checkFolder(_ path: String, label: String, directories: Bool) {
            let pattern = PathPattern(path)
            guard pattern.isValid, let folder = pattern.baseFolder(home: home, directories: directories) else { return }
            var isDirectory: ObjCBool = false
            if !FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory) || !isDirectory.boolValue {
                warnings.append("The folder for \(label) does not exist on this Mac.")
            } else if !PathPattern.isDirectoryWithoutLinks(folder, home: home) {
                warnings.append("The folder for \(label) is a link to another folder. Choose the real folder, because links are not followed.")
            }
        }
        for source in sources.transcriptList {
            checkFolder(source.path, label: source.name.isEmpty ? "a transcript source" : source.name,
                        directories: false)
        }
        for source in sources.timelineList {
            checkFolder(source.path, label: source.name.isEmpty ? "a timeline source" : source.name,
                        directories: false)
        }
        for source in sources.documentList {
            checkFolder(source.path, label: source.name.isEmpty ? "a document source" : source.name,
                        directories: true)
        }
        return warnings
    }

    private static func checkPath(_ path: String, label: String, problems: inout [String]) {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            problems.append("\(label) has no path.")
        } else if let problem = PathPattern.problem(in: trimmed) {
            problems.append("\(label) path \"\(trimmed)\": \(problem)")
        }
    }

    /// Parses strict 24-hour "HH:MM".
    public static func minutes(_ text: String) -> Int? {
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].count == 2, parts[1].count == 2,
              parts[0].allSatisfy({ $0.isASCII && $0.isNumber }),
              parts[1].allSatisfy({ $0.isASCII && $0.isNumber }),
              let hour = Int(parts[0]), let minute = Int(parts[1]),
              0...23 ~= hour, 0...59 ~= minute else { return nil }
        return hour * 60 + minute
    }
}
