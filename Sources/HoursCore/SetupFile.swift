import Foundation

public enum SetupFileError: Error, LocalizedError, Sendable, Equatable {
    case unsupportedVersion(Int)
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedVersion(let version):
            return version > SetupFile.currentVersion
                ? "This setup file needs a newer version of Work Hours."
                : "Setup file version \(version) is not supported."
        case .invalid(let message):
            return message
        }
    }
}

/// The whole setup as one JSON file. Missing lists mean "leave as it is".
public struct SetupFile: Codable, Sendable, Equatable {
    public static let currentVersion = 1

    public var version: Int
    public var me: [String]?
    public var projects: [ProjectDefinition]?
    public var codes: [TimeCode]?
    public var rules: [Rule]?
    public var sources: SourcesConfig?

    public init(version: Int = SetupFile.currentVersion, me: [String]? = nil,
                projects: [ProjectDefinition]? = nil, codes: [TimeCode]? = nil,
                rules: [Rule]? = nil, sources: SourcesConfig? = nil) {
        self.version = version
        self.me = me
        self.projects = projects
        self.codes = codes
        self.rules = rules
        self.sources = sources
    }

    /// Reads a setup file. Unknown keys are ignored and missing lists stay nil.
    public static func decode(_ data: Data) throws -> SetupFile {
        let file: SetupFile
        do {
            file = try JSONDecoder().decode(SetupFile.self, from: data)
        } catch {
            throw SetupFileError.invalid("The setup file is not valid JSON for Work Hours.")
        }
        guard file.version <= currentVersion, file.version >= 1 else {
            throw SetupFileError.unsupportedVersion(file.version)
        }
        return file
    }

    public static func decode(from url: URL) throws -> SetupFile {
        try decode(try Data(contentsOf: url))
    }

    /// Writes pretty JSON with sorted keys and unescaped slashes.
    public func encode() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    public static func encode(_ file: SetupFile) throws -> Data {
        try file.encode()
    }
}
