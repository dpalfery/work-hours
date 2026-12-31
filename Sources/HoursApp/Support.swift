import Darwin
import Foundation
import HoursCore
import ServiceManagement

public enum AppSettings {
    public static let runTimeMinutesKey = "dailyRunMinutes"
    public static let lastRunKey = "lastRun"
    public static let lastSyncKey = "lastSync"
    /// Whether Full Disk Access was on during the last run, so granting it later leads to a new one.
    public static let lastRunHadAccessKey = "lastRunHadAccess"
    public static let readerStatusesKey = "readerStatuses"
    public static let lastAppVersionKey = "lastAppVersion"
    public static let setupCompleteKey = "setupComplete"
    public static let loginItemInitializedKey = "loginItemInitialized"
    public static let syncServerKey = "syncServerURL"
    public static let meKey = "me"
    public static let startEmptySetupKey = "startEmptySetup"
    public static let defaultRunTimeMinutes = 7 * 60
}

/// Where the app keeps its data on this Mac.
public enum AppPaths {
    public static func storeURL(home: URL) -> URL {
        home.appending(path: "Library/Application Support/WorkHours/hours.sqlite")
    }
}

/// Launch policy that keeps reads from downloading dataless OneDrive files.
public enum LaunchPolicy {
    /// Call once at launch, before any file access. Returns the system call's result.
    @discardableResult
    public static func disableDatalessReads() -> Int32 {
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_PROCESS,
                       IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
    }
}

public enum AppInfo {
    public static var version: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0"
    }
}

public protocol AppClock: Sendable {
    var now: Date { get }
}

public struct SystemClock: AppClock {
    public init() {}
    public var now: Date { Date() }
}

/// The login item for the current app, registered through `SMAppService`.
public enum LoginItem {
    public static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    public static func enable() throws {
        guard SMAppService.mainApp.status != .enabled else { return }
        try SMAppService.mainApp.register()
    }

    public static func disable() throws {
        guard SMAppService.mainApp.status != .notRegistered else { return }
        try SMAppService.mainApp.unregister()
    }
}

public enum HoursText {
    /// A day such as "Thu, Dec 31", with the year when it is not this one.
    public static func day(_ day: DayKey, calendar: Calendar, now: Date = Date()) -> String {
        guard let start = day.interval(calendar: calendar)?.start else { return day.description }
        var style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
            .weekday(.abbreviated).month(.abbreviated).day()
        if calendar.component(.year, from: start) != calendar.component(.year, from: now) { style = style.year() }
        return start.formatted(style)
    }

    /// Hours to one decimal, such as "3.5 h".
    public static func hours(_ seconds: TimeInterval) -> String {
        String(format: "%.1f h", locale: Locale(identifier: "en_US_POSIX"), max(0, seconds) / 3600)
    }

    public static func hoursValue(_ seconds: TimeInterval) -> String {
        String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), max(0, seconds) / 3600)
    }
}

/// Suggested values for "Your name", read from the global git config in the app.
public enum GitIdentitySuggestion {
    public static func suggest() -> [String] {
        normalize([value(for: "user.name"), value(for: "user.email")].compactMap { $0 })
    }

    public static func normalize(_ values: [String]) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for value in values {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed.lowercased()).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }

    private static func value(for key: String) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = ["config", "--global", key]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
