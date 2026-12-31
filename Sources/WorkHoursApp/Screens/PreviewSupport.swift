import Foundation
import HoursApp
import HoursCore
import HoursStore
import SwiftUI
import SyncClient

/// A host that builds made-up preview data without touching the user's store, home or Keychain.
struct PreviewHost<Content: View>: View {
    let content: (AppEnvironment) -> Content
    @State private var environment: AppEnvironment?

    var body: some View {
        Group {
            if let environment {
                content(environment)
            } else {
                ProgressView("Loading preview…")
                    .frame(minWidth: 640, minHeight: 420)
            }
        }
        .task {
            if environment == nil {
                environment = await PreviewSupport.environment()
            }
        }
    }
}

@MainActor
enum PreviewSupport {
    static func environment() async -> AppEnvironment {
        let defaults = UserDefaults(suiteName: "WorkHoursPreview") ?? .standard
        defaults.removePersistentDomain(forName: "WorkHoursPreview")
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        let now = Date()
        let tokenStore = PreviewTokenStore()
        try? tokenStore.save("preview-token")
        defaults.set("https://sync.example.com", forKey: AppSettings.syncServerKey)
        defaults.set(now.addingTimeInterval(-3600), forKey: AppSettings.lastSyncKey)

        let readerNames = ["Git", "Browser", "Claude", "Codex", "Files"]
        let specs = readerNames.map {
            ReaderSpec(reader: PreviewReader(name: $0), kinds: [])
        }
        let statuses = [
            ReaderStatus(name: "Git", lastSuccess: now.addingTimeInterval(-3600),
                         note: "3 repos, 12 events"),
            ReaderStatus(name: "Browser", lastSuccess: now.addingTimeInterval(-3600),
                         note: "5 matching visits"),
            ReaderStatus(name: "Claude", error: "Needs Full Disk Access", needsAccess: true),
            ReaderStatus(name: "Codex", note: "Not installed"),
            ReaderStatus(name: "Files", lastSuccess: now.addingTimeInterval(-3600),
                         note: "2 changed documents", warnings: ["1 file skipped"]),
        ]
        if let data = try? JSONEncoder().encode(statuses) {
            defaults.set(data, forKey: AppSettings.readerStatusesKey)
        }

        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkHoursPreviewHome-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)

        let model: AppModel
        do {
            let store = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "Preview Mac")
            model = AppModel(store: store, readers: specs, clock: PreviewClock(date: now),
                             defaults: defaults, calendar: calendar, timeZone: calendar.timeZone,
                             home: home, machine: "Preview Mac", identitySuggestion: { ["preview"] },
                             tokenStore: tokenStore, appVersion: "preview", windowDays: 35)
            await seedFakeData(store: store, model: model, calendar: calendar, now: now)
        } catch {
            return AppEnvironment(previewError: "Could not make preview data.")
        }
        await model.refresh()
        return AppEnvironment(model: model)
    }

    private static func seedFakeData(store: HoursStore, model: AppModel, calendar: Calendar,
                                     now: Date) async {
        let setup = SetupFile(
            version: 1,
            projects: [
                ProjectDefinition(name: "ORCH", patterns: ["orch|orchard[ -]?health|\\borch\\b"]),
                ProjectDefinition(name: "LARK", patterns: ["lark[ -]?insurance|\\blark\\b"]),
                ProjectDefinition(name: "ELM", patterns: ["flyelm|/ELM/|\\bELM\\b|elm airport"]),
                ProjectDefinition(name: "paper-boat", patterns: ["paper-?boat|paper-?dash|paper-?squad"]),
            ],
            codes: [
                TimeCode(code: "ORCH", name: "Orchard Health", projects: ["ORCH"]),
                TimeCode(code: "LARK", name: "Lark Insurance", projects: ["LARK"]),
                TimeCode(code: "ELM", name: "Elm Airport", projects: ["ELM"]),
                TimeCode(code: "PRESALES", name: "Business development / pre-sales"),
                TimeCode(code: "INTERNAL", name: "Company internal"),
            ],
            rules: [
                Rule(id: UUID(uuidString: "6B1F0B1E-0000-4000-8000-000000000001")!,
                     name: "Paper-boat daytime",
                     match: .init(projects: ["paper-boat"]),
                     when: .init(days: Weekday.workdays, from: "08:00", to: "18:00"),
                     assign: [.init(code: "ORCH", maxHoursPerDay: 2), .init(code: "PRESALES")],
                     leftover: .review, outsideWindow: .ignore),
            ]
        )
        try? await store.importSetup(setup)
        let today = calendar.startOfDay(for: now)
        func day(_ offset: Int) -> Date {
            calendar.date(byAdding: .day, value: offset, to: today) ?? today
        }
        func at(_ offset: Int, _ hour: Double) -> Date {
            let start = day(offset)
            return calendar.date(byAdding: .minute, value: Int(hour * 60), to: start) ?? start
        }
        let evidence: [Evidence] = [
            Evidence(id: "p1", kind: .call, start: at(-1, 9), end: at(-1, 10), project: "ORCH",
                     machine: "Preview Mac", localDetail: "ORCH kickoff call"),
            Evidence(id: "p2", kind: .appFocus, start: at(-1, 10.15), end: at(-1, 11),
                     project: nil, machine: "Preview Mac", app: "com.apple.Xcode"),
            Evidence(id: "p3", kind: .commit, start: at(-1, 10.5), project: "paper-boat",
                     machine: "Preview Mac", localDetail: "Rule engine commit"),
            Evidence(id: "p4", kind: .prompt, start: at(-1, 10.67), project: "paper-boat",
                     machine: "Preview Mac", localDetail: "Refactor prompt"),
            Evidence(id: "p5", kind: .commit, start: at(-1, 13), project: "Unknown Client",
                     machine: "Preview Mac", localDetail: "Design doc review"),
            Evidence(id: "p6", kind: .commit, start: at(-1, 14), project: "repo:preview-project",
                     machine: "Preview Mac", localDetail: "Personal notes"),
            Evidence(id: "p7", kind: .call, start: at(-1, 16), end: at(-1, 16.5), project: "LARK",
                     machine: "Work Mac"),
            Evidence(id: "p8", kind: .appFocus, start: at(-1, 19), end: at(-1, 20),
                     project: nil, machine: "Preview Mac", app: "com.apple.Safari"),
            Evidence(id: "p12", kind: .appFocus, start: at(-1, 13), end: at(-1, 14.5),
                     project: nil, machine: "Preview Mac", app: "com.apple.TextEdit"),
            Evidence(id: "p9", kind: .commit, start: at(0, 9.5), project: "ORCH",
                     machine: "Preview Mac", localDetail: "ORCH bug fix"),
            Evidence(id: "p10", kind: .appFocus, start: at(0, 9), end: at(0, 10),
                     project: nil, machine: "Preview Mac", app: "com.apple.Xcode"),
            Evidence(id: "p11", kind: .call, start: at(-2, 11), end: at(-2, 12), project: "ELM",
                     machine: "Preview Mac", localDetail: "ELM planning call"),
        ]
        let start = calendar.date(byAdding: .day, value: -3, to: today) ?? today
        let end = calendar.date(byAdding: .day, value: 1, to: today) ?? now
        try? await store.replaceEvidence(evidence,
                                         kinds: [.call, .commit, .prompt, .appFocus, .webVisit],
                                         in: DateInterval(start: start, end: end))
        try? await store.save(Correction(start: at(-1, 12), end: at(-1, 12.5), code: "ELM"))
        await model.refresh()
        let earlierDay = DayKey(day(-2), calendar: calendar)
        if let result = model.result(for: earlierDay) {
            try? await store.confirm(result, at: now)
        }
    }
}

private struct PreviewClock: AppClock {
    let date: Date
    var now: Date { date }
}

private struct PreviewReader: EvidenceReader {
    let name: String
    func read(_ interval: DateInterval, context: ReaderContext) throws -> ReaderResult {
        ReaderResult(evidence: [], note: "Preview")
    }
}

private final class PreviewTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?

    func save(_ token: String) throws {
        lock.lock()
        self.token = token
        lock.unlock()
    }

    func read() throws -> String? {
        lock.lock()
        defer { lock.unlock() }
        return token
    }

    func delete() throws {
        lock.lock()
        token = nil
        lock.unlock()
    }
}
