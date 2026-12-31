import CryptoKit
import Foundation

/// One sign of activity found on a Mac. Readers produce these; the engine turns them into hours.
public struct Evidence: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable {
        case commit            // a commit authored by the user
        case gitAction         // checkout, merge, rebase, pull or push from a reflog
        case prompt            // a prompt the user typed into an AI tool
        case agentActivity     // automated AI activity, bucketed to 5 minutes
        case call              // a stretch of a transcript with someone talking
        case callTail          // transcript time after a gap of 10+ minutes: possibly a forgotten recording
        case journalMeeting    // a timed meeting in the journal
        case journalNote       // any other timed journal entry
        case plannedMeeting    // a meeting listed in a morning brief; not proof of attendance
        case fileEdit          // a document last saved by the user
        case fileShared        // a changed document whose editor is unknown
        case webVisit          // a page visit that matched a project
        case appFocus          // an app in front; `app` holds the bundle ID, `project` is nil
    }

    /// `app` value of an `.appFocus` item that spans a day whose usage records were readable. It says
    /// "this Mac would have shown any use", and is not itself a sign that anyone was there.
    public static let usageRecorded = "usage-recorded"

    /// `machine` value of a commit this Mac only received: a fetch, a web merge, or a reflog since deleted.
    /// Presence at any Mac can vouch for it. The Mac that made the commit reports it under its own name.
    public static let elsewhere = "elsewhere"

    /// Stable across Macs when both can see the same thing (see `Evidence.id(...)`).
    public let id: String
    public let kind: Kind
    public let start: Date
    /// Equal to `start` for a moment in time.
    public let end: Date
    public let project: String?
    public let machine: String
    public let app: String?
    /// Shown in the review window on this Mac only. Never synced.
    public let localDetail: String?

    public init(id: String, kind: Kind, start: Date, end: Date? = nil, project: String?,
                machine: String, app: String? = nil, localDetail: String? = nil) {
        self.id = id
        self.kind = kind
        self.start = start
        self.end = max(end ?? start, start)
        self.project = project
        self.machine = machine
        self.app = app
        self.localDetail = localDetail
    }

    /// Builds an ID from natural keys. For things both Macs can see (commit SHA, Granola ID and
    /// segment start, journal line, OneDrive relative path and modified time) leave the machine
    /// name out so duplicates collapse. For per-Mac things (app focus, visits, reflogs) include it.
    public static func id(_ kind: Kind, _ keys: String...) -> String {
        let raw = ([kind.rawValue] + keys).joined(separator: "\u{1F}")
        return SHA256.hash(data: Data(raw.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }

    /// The copy that may leave this Mac.
    public var forSync: Evidence {
        Evidence(id: id, kind: kind, start: start, end: end, project: project, machine: machine, app: app)
    }
}
