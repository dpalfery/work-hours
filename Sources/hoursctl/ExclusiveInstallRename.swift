import Darwin
import Foundation

/// Publishes a staged `Work Hours.app` without ever replacing an existing bundle.
enum ExclusiveInstallRename {
    private static let appName = "Work Hours.app"

    static func run(_ operands: [String]) -> Int32 {
        guard operands.count == 2,
              let sourceComponents = pathComponents(operands[0]),
              let destinationComponents = pathComponents(operands[1]),
              sourceComponents.last == appName,
              destinationComponents.last == appName else {
            return 2
        }
        let destinationParent = Array(destinationComponents.dropLast())
        let sourceParent = Array(sourceComponents.dropLast())
        guard sourceParent.count == destinationParent.count + 1,
              Array(sourceParent.dropLast()) == destinationParent,
              let stagingName = sourceParent.last,
              stagingName != appName,
              stagingDirectoryState(path: absolutePath(sourceParent)) != .notPrivate else {
            return 2
        }

        let source = absolutePath(sourceComponents)
        let destination = absolutePath(destinationComponents)
        let result = source.withCString { sourcePath in
            destination.withCString { destinationPath in
                renamex_np(sourcePath, destinationPath, UInt32(RENAME_EXCL))
            }
        }
        guard result != 0 else { return 0 }
        return errno == EEXIST ? 3 : 1
    }

    private static func pathComponents(_ path: String) -> [String]? {
        guard path.hasPrefix("/"), !path.contains("\0") else { return nil }
        var trimmed = path
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        let parts = trimmed.split(separator: "/", omittingEmptySubsequences: false)
        let components = parts.dropFirst().map(String.init)
        guard !components.isEmpty,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return nil
        }
        return components
    }

    private static func absolutePath(_ components: [String]) -> String {
        components.isEmpty ? "/" : "/" + components.joined(separator: "/")
    }

    private enum StagingDirectoryState {
        case privateDirectory
        case unavailable
        case notPrivate
    }

    private static func stagingDirectoryState(path: String) -> StagingDirectoryState {
        var info = stat()
        guard path.withCString({ lstat($0, &info) }) == 0 else { return .unavailable }
        let type = info.st_mode & mode_t(S_IFMT)
        let permissions = info.st_mode & 0o777
        guard type == mode_t(S_IFDIR),
              info.st_uid == geteuid(),
              permissions == 0o700 else {
            return .notPrivate
        }
        return .privateDirectory
    }
}
