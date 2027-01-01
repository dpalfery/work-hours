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
              stagingName != appName else {
            return 2
        }

        // Anchor every check and the rename on directory descriptors so a path
        // swapped between check and use cannot redirect the publication.
        let parentFD = absolutePath(destinationParent).withCString {
            open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        }
        guard parentFD >= 0 else { return 1 }
        defer { close(parentFD) }

        let stagingFD = stagingName.withCString {
            openat(parentFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard stagingFD >= 0 else {
            return errno == ENOENT ? 1 : 2
        }
        defer { close(stagingFD) }

        guard stagingDirectoryIsPrivate(stagingFD) else { return 2 }
        guard sourceLeafIsDirectory(stagingFD) else { return 2 }

        let result = appName.withCString { sourceName in
            appName.withCString { destinationName in
                renameatx_np(
                    stagingFD, sourceName, parentFD, destinationName, UInt32(RENAME_EXCL)
                )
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

    private static func stagingDirectoryIsPrivate(_ fd: Int32) -> Bool {
        var info = stat()
        guard fstat(fd, &info) == 0 else { return false }
        let type = info.st_mode & mode_t(S_IFMT)
        let permissions = info.st_mode & 0o777
        return type == mode_t(S_IFDIR)
            && info.st_uid == geteuid()
            && permissions == 0o700
    }

    private static func sourceLeafIsDirectory(_ stagingFD: Int32) -> Bool {
        let leafFD = appName.withCString {
            openat(stagingFD, $0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        if leafFD >= 0 {
            close(leafFD)
            return true
        }
        // A missing leaf is left to the rename to report as a conflict-free
        // failure; ENOENT must not be treated as an invalid operand.
        return errno == ENOENT
    }
}
