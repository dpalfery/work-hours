import Foundation
import SQLiteReader

public enum FullDiskAccess {
    /// The Full Disk Access page in System Settings.
    public static let settingsURL = URL(
        string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_AllFiles"
    )!

    private static let protectedFiles = [
        "Library/Safari/History.db",
        "Library/Application Support/Knowledge/knowledgeC.db",
        "Library/Application Support/com.apple.TCC/TCC.db",
        "Library/Messages/chat.db",
        "Library/Biome/streams/restricted/ScreenTime.AppUsage/local",
    ]

    /// Whether a protected file under `home` can be opened, without prompting.
    public static func isGranted(home: URL) -> Bool {
        var openedOne = false
        for relative in protectedFiles {
            switch FileChecks.access(home.appendingPathComponent(relative).path) {
            case .readable:
                openedOne = true
            case .refused:
                return false
            case .missing:
                continue
            }
        }
        return openedOne
    }
}
