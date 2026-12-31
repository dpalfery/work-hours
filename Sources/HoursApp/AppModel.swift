import Foundation
import HoursCore
import HoursEngine
import HoursStore
import MacUsageReader
import Observation
import SyncClient

public struct ReaderStatus: Codable, Sendable, Equatable, Identifiable {
    public var name: String
    public var lastSuccess: Date?
    public var note: String
    public var warnings: [String]
    public var error: String?
    public var needsAccess: Bool
    public var duration: TimeInterval?

    public var id: String { name }

    public init(name: String, lastSuccess: Date? = nil, note: String = "", warnings: [String] = [],
                error: String? = nil, needsAccess: Bool = false, duration: TimeInterval? = nil) {
        self.name = name
        self.lastSuccess = lastSuccess
        self.note = note
        self.warnings = warnings
        self.error = error
        self.needsAccess = needsAccess
        self.duration = duration
    }
}

public enum SyncStatus: Sendable, Equatable {
    case disabled
    case idle
    case syncing
    case succeeded(date: Date, pushed: Int, pulled: Int)
    case failed(String)

    public var isFailure: Bool {
        if case .failed = self { return true }
        return false
    }

    public var message: String {
        switch self {
        case .disabled: return "Sync is not set up"
        case .idle: return "Not synced yet"
        case .syncing: return "Syncing…"
        case .succeeded(let date, _, _): return "Synced \(date.formatted(date: .omitted, time: .shortened))"
        case .failed(let message): return message
        }
    }
}

/// Totals by code before and after a proposed rule change, without saving anything.
public struct RulePreview: Sendable, Equatable {
    public var days: [DayKey]
    public var before: [String: TimeInterval]
    public var after: [String: TimeInterval]

    public init(days: [DayKey], before: [String: TimeInterval], after: [String: TimeInterval]) {
        self.days = days
        self.before = before
        self.after = after
    }
}

private struct Snapshot: Sendable {
    var results: [DayKey: DayResult]
    var rules: [Rule]
    var codes: [TimeCode]
    var projects: [ProjectDefinition]
    var sources: SourcesConfig
    var workday: Workday
    var today: DayKey
    var yesterdayDay: DayKey
    var yesterdayTotals: [String: TimeInterval]
    var weekTotals: [String: TimeInterval]
    var daysNeedingReview: [DayKey]
    var hoursNeedingReview: TimeInterval
}

@MainActor
@Observable
public final class AppModel {
    public let store: HoursStore
    private let customSpecs: [ReaderSpec]?
    public var specs: [ReaderSpec] { customSpecs ?? DefaultReaders.specs(sources: sources) }
    public let clock: any AppClock
    public let defaults: UserDefaults
    public let calendar: Calendar
    public let home: URL
    public let machine: String
    public let tokenStore: any TokenStore
    public let appVersion: String
    public let windowDays: Int
    public let collector = Collector()

    public private(set) var results: [DayKey: DayResult] = [:]
    public private(set) var rules: [Rule] = []
    public private(set) var codes: [TimeCode] = []
    public private(set) var projects: [ProjectDefinition] = []
    public private(set) var sources: SourcesConfig = SourcesConfig()
    public private(set) var workday: Workday = .default
    public private(set) var readerStatuses: [ReaderStatus] = []
    public private(set) var syncStatus: SyncStatus = .disabled
    public private(set) var lastSyncAt: Date?
    public private(set) var fullDiskAccessGranted = false
    public private(set) var isRunning = false
    public private(set) var isSyncing = false
    public private(set) var lastError: String?
    public private(set) var today: DayKey
    public private(set) var yesterdayDay: DayKey
    public private(set) var yesterdayTotals: [String: TimeInterval] = [:]
    public private(set) var weekTotals: [String: TimeInterval] = [:]
    public private(set) var daysNeedingReview: [DayKey] = []
    public private(set) var hoursNeedingReview: TimeInterval = 0
    public private(set) var meWasSet: Bool
    public let suggestedMe: [String]

    public var lastRun: Date? {
        didSet { defaults.set(lastRun, forKey: AppSettings.lastRunKey) }
    }

    public var runTimeMinutes: Int {
        didSet { defaults.set(runTimeMinutes, forKey: AppSettings.runTimeMinutesKey) }
    }

    public var syncServerURL: String {
        didSet { defaults.set(syncServerURL, forKey: AppSettings.syncServerKey) }
    }

    public var hasCompletedSetup: Bool {
        didSet { defaults.set(hasCompletedSetup, forKey: AppSettings.setupCompleteKey) }
    }

    /// Plain names or email parts that identify the user. Kept per Mac in UserDefaults.
    public var me: [String] {
        didSet {
            defaults.set(me, forKey: AppSettings.meKey)
            meWasSet = true
        }
    }

    /// Whether the user chose "Start empty" on the setup step.
    public var startedEmptySetup: Bool {
        didSet { defaults.set(startedEmptySetup, forKey: AppSettings.startEmptySetupKey) }
    }

    @ObservationIgnored public var onReload: (@MainActor () -> Void)?
    @ObservationIgnored private var changeTask: Task<Void, Never>?
    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    @ObservationIgnored private var followUpTask: Task<Void, Never>?
    @ObservationIgnored private var reloadPending = false
    @ObservationIgnored private var lastSyncAttempt: Date?
    @ObservationIgnored private var refreshCount = 0
    @ObservationIgnored private var shownRefresh = 0
    /// Set when what was read before is out of date, such as after a project changes.
    @ObservationIgnored private var needsFullRead = false
    /// Days read on first launch, after a long absence, or when everything must be read again.
    private static let fullReadDays = 31

    public init(store: HoursStore, readers: [ReaderSpec]? = nil, clock: any AppClock = SystemClock(),
                defaults: UserDefaults = .standard, calendar: Calendar? = nil,
                timeZone: TimeZone = .current, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                machine: String = Host.current().localizedName ?? "this Mac",
                identitySuggestion: () -> [String] = GitIdentitySuggestion.suggest,
                tokenStore: any TokenStore = KeychainTokenStore(),
                appVersion: String = AppInfo.version, windowDays: Int = 35) {
        self.store = store
        self.customSpecs = readers
        self.clock = clock
        self.defaults = defaults
        var resolved = calendar ?? Calendar(identifier: .gregorian)
        if calendar == nil { resolved.timeZone = timeZone }
        self.calendar = resolved
        self.home = home
        self.machine = machine
        let hasStoredMe = defaults.object(forKey: AppSettings.meKey) != nil
        let suggested = hasStoredMe ? [] : GitIdentitySuggestion.normalize(identitySuggestion())
        self.suggestedMe = suggested
        self.meWasSet = hasStoredMe
        self.me = hasStoredMe ? (defaults.stringArray(forKey: AppSettings.meKey) ?? []) : suggested
        self.startedEmptySetup = defaults.bool(forKey: AppSettings.startEmptySetupKey)
        self.tokenStore = tokenStore
        self.appVersion = appVersion
        self.windowDays = max(1, windowDays)
        let saved = defaults.data(forKey: AppSettings.readerStatusesKey)
            .flatMap { try? JSONDecoder().decode([ReaderStatus].self, from: $0) } ?? []
        let initialSpecs = readers ?? DefaultReaders.specs(sources: SourcesConfig())
        self.readerStatuses = initialSpecs.map { reader in
            saved.first { $0.name == reader.name } ?? ReaderStatus(name: reader.name)
        }
        let now = clock.now
        self.today = DayKey(now, calendar: resolved)
        let yesterday = resolved.date(byAdding: .day, value: -1, to: now) ?? now
        self.yesterdayDay = DayKey(yesterday, calendar: resolved)
        self.lastRun = defaults.object(forKey: AppSettings.lastRunKey) as? Date
        self.lastSyncAt = defaults.object(forKey: AppSettings.lastSyncKey) as? Date
        if defaults.object(forKey: AppSettings.runTimeMinutesKey) != nil {
            self.runTimeMinutes = defaults.integer(forKey: AppSettings.runTimeMinutesKey)
        } else {
            self.runTimeMinutes = AppSettings.defaultRunTimeMinutes
        }
        self.syncServerURL = defaults.string(forKey: AppSettings.syncServerKey) ?? ""
        self.hasCompletedSetup = defaults.bool(forKey: AppSettings.setupCompleteKey)
        self.syncStatus = self.syncServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? .disabled : .idle
        self.changeTask = Task { [weak self] in
            for await _ in store.changes {
                guard let self else { return }
                self.scheduleReload()
            }
        }
    }

    // MARK: - Launch and schedule

    /// Checks the app version for the sync cursor, refreshes permission state and calculations.
    public func start() async {
        await checkVersionForSyncCursor()
        refreshPermission()
        await refresh()
    }

    /// When the app version differs from the one that last ran, resets the sync cursor to 0.
    public func checkVersionForSyncCursor() async {
        guard defaults.string(forKey: AppSettings.lastAppVersionKey) != appVersion else { return }
        do {
            var state = try await store.syncState()
            if state.cursor != 0 {
                state.cursor = 0
                try await store.setSyncState(state)
            }
        } catch {
            // Keep the old version recorded so the reset is retried next launch.
            return
        }
        defaults.set(appVersion, forKey: AppSettings.lastAppVersionKey)
    }

    public func refreshPermission() {
        fullDiskAccessGranted = FullDiskAccess.isGranted(home: home)
        if fullDiskAccessGranted, defaults.object(forKey: AppSettings.lastRunHadAccessKey) as? Bool == false {
            needsFullRead = true
        }
    }

    /// Runs the scheduled check: due run first, otherwise the 15-minute sync check.
    public func tick() async {
        let now = clock.now
        if DayKey(now, calendar: calendar) != today { await refresh() }
        if needsFullRead || Schedule.isRunDue(now: now, lastRun: lastRun, runTimeMinutes: runTimeMinutes, calendar: calendar) {
            _ = await runNow()
        } else {
            await syncIfDue()
        }
    }

    // MARK: - Running

    /// Runs every reader for whole days from the oldest unconfirmed day in the last 7 to now.
    /// Returns false when a run is already in progress.
    @discardableResult
    public func runNow() async -> Bool {
        guard !isRunning else { return false }
        isRunning = true
        defer { isRunning = false }
        // The saved codes may not be loaded yet, and without them setup looks unfinished.
        if hasCompletedSetup, !setupStepIsDone { await refresh() }
        guard canRead else { return false }

        let now = clock.now
        if hasServerSetting { _ = await syncNow() }
        refreshPermission()
        let hadAccess = fullDiskAccessGranted
        let interval: DateInterval
        let context: ReaderContext
        let activeSpecs: [ReaderSpec]
        do {
            interval = try await runInterval(now: now)
            let currentSources = try await store.sourcesConfig()
            let currentWorkday = try await store.workday()
            sources = currentSources
            workday = currentWorkday
            syncReaderStatuses()
            context = ReaderContext(home: home, machine: machine,
                                    matcher: ProjectMatcher(try await store.projects(),
                                                            codeFolders: currentSources.codeFolderList,
                                                            home: home),
                                    me: me, timeZone: calendar.timeZone, sources: currentSources)
            activeSpecs = customSpecs ?? DefaultReaders.specs(sources: currentSources)
        } catch {
            lastError = Self.message(for: error)
            return false
        }

        needsFullRead = false

        let report = await collector.run(specs: activeSpecs, interval: interval, context: context,
                                         store: store, now: clock.now)
        guard let report else {
            lastError = "A run is already in progress"
            return false
        }
        apply(report)
        saveStatuses()
        if customSpecs == nil {
            // A removed source must not leave its time behind on days that are read again.
            do {
                try await store.replaceEvidence([], kinds: DefaultReaders.unownedKinds(in: activeSpecs), in: interval)
            } catch {
                lastError = Self.message(for: error)
            }
        }
        lastRun = clock.now
        defaults.set(hadAccess, forKey: AppSettings.lastRunHadAccessKey)
        if hasServerSetting { _ = await syncNow() }
        await refresh()
        if let storeError = report.storeError { lastError = storeError }
        return true
    }

    private func runInterval(now: Date) async throws -> DateInterval {
        var oldest: DayKey?
        let startOfToday = calendar.startOfDay(for: now)
        for offset in stride(from: 6, through: 0, by: -1) {
            guard let date = calendar.date(byAdding: .day, value: -offset, to: startOfToday) else { continue }
            let key = DayKey(date, calendar: calendar)
            if try await store.confirmed(key) == nil {
                oldest = key
                break
            }
        }
        // Days missed while the app was closed, and everything when it all has to be read again.
        let missed = lastRun.map { calendar.dateComponents([.day], from: calendar.startOfDay(for: $0),
                                                           to: startOfToday).day ?? 0 } ?? Self.fullReadDays
        let back = needsFullRead ? Self.fullReadDays : min(missed, Self.fullReadDays)
        if back > 6, let date = calendar.date(byAdding: .day, value: -back, to: startOfToday) {
            return DateInterval(start: date, end: now)
        }
        let startKey = oldest ?? DayKey(now, calendar: calendar)
        let start = startKey.interval(calendar: calendar)?.start ?? startOfToday
        return DateInterval(start: start, end: max(now, start))
    }

    private func apply(_ report: CollectionReport) {
        for outcome in report.outcomes {
            if let index = readerStatuses.firstIndex(where: { $0.name == outcome.name }) {
                var status = readerStatuses[index]
                if outcome.succeeded {
                    status.lastSuccess = report.ranAt
                    status.note = outcome.note
                    status.warnings = outcome.warnings
                    status.error = nil
                    status.needsAccess = false
                } else if outcome.notInstalled {
                    status.note = "Not installed"
                    status.warnings = []
                    status.error = nil
                    status.needsAccess = false
                } else {
                    status.error = outcome.error ?? "Read failed"
                    status.warnings = []
                    status.needsAccess = outcome.needsFullDiskAccess
                }
                status.duration = outcome.duration
                readerStatuses[index] = status
            } else {
                readerStatuses.append(ReaderStatus(
                    name: outcome.name, lastSuccess: outcome.succeeded ? report.ranAt : nil,
                    note: outcome.note, warnings: outcome.warnings, error: outcome.error,
                    needsAccess: outcome.needsFullDiskAccess, duration: outcome.duration
                ))
            }
        }
    }

    private func saveStatuses() {
        defaults.set(try? JSONEncoder().encode(readerStatuses), forKey: AppSettings.readerStatusesKey)
    }

    private func syncReaderStatuses() {
        let names = specs.map(\.name)
        let known = Set(names)
        readerStatuses.removeAll { !known.contains($0.name) }
        for name in names where !readerStatuses.contains(where: { $0.name == name }) {
            readerStatuses.append(ReaderStatus(name: name))
        }
        let order = Dictionary(names.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: min)
        readerStatuses.sort { (order[$0.name] ?? Int.max) < (order[$1.name] ?? Int.max) }
    }

    // MARK: - Calculations

    /// Recalculates results from the store off the main thread. Called by store changes too.
    public func refresh() async {
        refreshCount += 1
        let turn = refreshCount
        let now = clock.now
        let store = self.store
        let calendar = self.calendar
        let windowDays = self.windowDays
        do {
            let snapshot = try await Task.detached(priority: .utility) { () -> Snapshot in
                let rules = try await store.rules()
                let codes = try await store.codes()
                let projects = try await store.projects()
                let sources = try await store.sourcesConfig()
                let workday = try await store.workday()
                let engine = Engine(calendar: calendar, workday: workday.window)
                var results: [DayKey: DayResult] = [:]
                let startOfToday = calendar.startOfDay(for: now)
                for offset in 0..<windowDays {
                    guard let date = calendar.date(byAdding: .day, value: -offset, to: startOfToday) else { continue }
                    let key = DayKey(date, calendar: calendar)
                    guard let interval = key.interval(calendar: calendar) else { continue }
                    if let confirmed = try await store.confirmed(key) {
                        results[key] = confirmed
                        continue
                    }
                    let evidence = try await store.evidence(in: interval)
                    let corrections = try await store.corrections(in: interval)
                    results[key] = engine.result(for: key, evidence: evidence, rules: rules,
                                                 codes: codes, corrections: corrections)
                }
                let yesterdayDate = calendar.date(byAdding: .day, value: -1, to: now) ?? now
                let yesterdayDay = DayKey(yesterdayDate, calendar: calendar)
                let yesterdayTotals = results[yesterdayDay]?.totals ?? [:]
                var weekTotals: [String: TimeInterval] = [:]
                if let week = calendar.dateInterval(of: .weekOfYear, for: now) {
                    for (key, result) in results {
                        guard let dayInterval = key.interval(calendar: calendar) else { continue }
                        if dayInterval.start >= week.start && dayInterval.start < week.end {
                            for (code, seconds) in result.totals {
                                weekTotals[code, default: 0] += seconds
                            }
                        }
                    }
                }
                var reviewDays: [DayKey] = []
                var reviewHours: TimeInterval = 0
                for (key, result) in results where result.confirmedAt == nil {
                    let review = result.allocations.filter { $0.status == .review }
                    if !review.isEmpty {
                        reviewDays.append(key)
                        reviewHours += review.reduce(0) { $0 + $1.duration }
                    }
                }
                return Snapshot(results: results, rules: rules, codes: codes, projects: projects,
                                sources: sources, workday: workday,
                                today: DayKey(now, calendar: calendar), yesterdayDay: yesterdayDay,
                                yesterdayTotals: yesterdayTotals, weekTotals: weekTotals,
                                daysNeedingReview: reviewDays.sorted(), hoursNeedingReview: reviewHours)
            }.value
            // A newer calculation may have finished first; do not replace its result.
            guard turn > shownRefresh else { return }
            shownRefresh = turn
            lastError = nil
            results = snapshot.results
            rules = snapshot.rules
            codes = snapshot.codes
            projects = snapshot.projects
            let sourcesChanged = snapshot.sources != sources
            sources = snapshot.sources
            workday = snapshot.workday
            if sourcesChanged { syncReaderStatuses() }
            today = snapshot.today
            yesterdayDay = snapshot.yesterdayDay
            yesterdayTotals = snapshot.yesterdayTotals
            weekTotals = snapshot.weekTotals
            daysNeedingReview = snapshot.daysNeedingReview
            hoursNeedingReview = snapshot.hoursNeedingReview
            onReload?()
        } catch {
            lastError = Self.message(for: error)
        }
    }

    private func scheduleReload() {
        if reloadTask != nil {
            reloadPending = true
            return
        }
        reloadTask = Task { [weak self] in
            guard let self else { return }
            await self.runReloadLoop()
        }
    }

    private func runReloadLoop() async {
        while true {
            reloadPending = false
            await refresh()
            if !reloadPending { break }
        }
        reloadTask = nil
    }

    /// Waits for any store-change recalculations already queued to finish.
    public func waitForPendingReloads() async {
        for _ in 0..<3 { await Task.yield() }
        while reloadTask != nil {
            await Task.yield()
        }
    }

    /// Waits for the read-and-recalculate started by a settings save to finish.
    public func waitForFollowUp() async {
        await followUpTask?.value
        await waitForPendingReloads()
    }

    /// Before setup is done nothing is read, because macOS would ask for folders without an explanation.
    private func scheduleFollowUpRead() {
        guard canRead else { return }
        followUpTask = Task { [weak self] in
            await self?.tick()
        }
    }

    public func result(for day: DayKey) -> DayResult? {
        results[day]
    }

    public var dayResults: [DayResult] {
        results.values.sorted { $0.day < $1.day }
    }

    /// Results for the unconfirmed days in the model's window, newest first.
    public var unconfirmedDays: [DayKey] {
        results.filter { $0.value.confirmedAt == nil }.keys.sorted(by: >)
    }

    public var problems: [String] {
        var list: [String] = []
        if !fullDiskAccessGranted { list.append("Full Disk Access is off") }
        for status in readerStatuses {
            if let error = status.error { list.append("\(status.name): \(error)") }
        }
        if case .failed(let message) = syncStatus { list.append("Sync: \(message)") }
        if let lastError { list.append(lastError) }
        return list
    }

    public func markSetupComplete() {
        hasCompletedSetup = true
    }

    // MARK: - Setup file

    public var setupStepState: SetupStepState {
        SetupStepLogic.state(hasCodes: !codes.isEmpty, startedEmpty: startedEmptySetup,
                             meConfirmed: meWasSet)
    }

    public var setupStepIsDone: Bool { setupStepState.isDone }

    /// Nothing but the Test button in Sources reads before setup is done.
    public var canRead: Bool { hasCompletedSetup && setupStepIsDone }

    /// Confirms "Your name". An empty list is allowed and counts as confirmed.
    public func confirmMe(_ values: [String]? = nil) {
        let old = me
        me = GitIdentitySuggestion.normalize(values ?? me)
        guard me != old else { return }
        needsFullRead = true
        scheduleFollowUpRead()
    }

    public func markStartEmpty() {
        startedEmptySetup = true
    }

    public func setupProblems(in setup: SetupFile) async throws -> [String] {
        let projects = try await store.projects()
        let codes = try await store.codes()
        return SetupValidation.problems(in: setup, existingProjects: projects, existingCodes: codes,
                                        existingSources: sources)
    }

    public func setupImportCounts(for setup: SetupFile) async throws -> SetupImportCounts {
        let projects = try await store.projects()
        let codes = try await store.codes()
        let rules = try await store.rules()
        return SetupImportLogic.counts(for: setup, projects: projects, codes: codes, rules: rules)
    }

    /// Validates and imports a setup file in one store transaction. Throws `SetupImportError` when
    /// there is any problem, and saves nothing in that case.
    @discardableResult
    public func importSetup(_ setup: SetupFile) async throws -> SetupImportCounts {
        let problems = try await setupProblems(in: setup)
        guard problems.isEmpty else { throw SetupImportError(problems: problems) }
        let counts = try await setupImportCounts(for: setup)
        try await store.importSetup(setup)
        if let newMe = setup.me { me = GitIdentitySuggestion.normalize(newMe) }
        if let incoming = setup.sources {
            let merged = sources.perMac.merging(incoming.perMac)
            try await store.saveSourcesConfig(merged)
            sources = merged
            if incoming.workday != nil { workday = try await store.workday() }
        }
        needsFullRead = true
        await refresh()
        if codes.isEmpty { startedEmptySetup = true }
        scheduleFollowUpRead()
        return counts
    }

    /// The current setup, ready to write as JSON.
    public func exportSetup() async throws -> SetupFile {
        let projects = try await store.projects()
        let codes = try await store.codes()
        let rules = try await store.rules()
        let currentWorkday = try await store.workday()
        let currentSources = try await store.sourcesConfig()
        let exportedSources = SourcesConfig(
            off: currentSources.offList,
            codeFolders: currentSources.codeFolderList,
            workday: currentWorkday,
            transcripts: currentSources.transcriptList,
            timelines: currentSources.timelineList,
            documents: currentSources.documentList
        )
        return SetupFile(version: SetupFile.currentVersion, me: meWasSet ? me : nil,
                         projects: projects, codes: codes, rules: rules, sources: exportedSources)
    }

    // MARK: - Sources

    public var sourcesWithWorkday: SourcesConfig {
        var combined = sources
        combined.workday = workday
        return combined
    }

    /// Problems with a candidate sources section, in plain English.
    public func sourcesProblems(in candidate: SourcesConfig) -> [String] {
        SourcesValidation.problems(in: candidate)
    }

    public func sourcesWarnings(in candidate: SourcesConfig) -> [String] {
        SourcesValidation.warnings(in: candidate, home: home)
    }

    /// Saves the per-Mac source settings and any workday, then reads the last 31 days again.
    public func saveSources(_ candidate: SourcesConfig) async throws {
        let problems = SourcesValidation.problems(in: candidate)
        guard problems.isEmpty else { throw SetupImportError(problems: problems) }
        let merged = sources.perMac.merging(candidate.perMac)
        try await store.saveSourcesConfig(merged)
        if let newWorkday = candidate.workday {
            try await store.saveWorkday(newWorkday)
        }
        sources = merged
        workday = try await store.workday()
        needsFullRead = true
        syncReaderStatuses()
        await refresh()
        scheduleFollowUpRead()
    }

    /// Reads the last `days` days with a candidate sources section, saving nothing.
    public func testSources(_ candidate: SourcesConfig, days: Int = 7) async -> SourcesTestReport {
        let count = max(1, days)
        let now = clock.now
        let startOfToday = calendar.startOfDay(for: now)
        let start = calendar.date(byAdding: .day, value: -(count - 1), to: startOfToday) ?? startOfToday
        let interval = DateInterval(start: start, end: max(now, start.addingTimeInterval(1)))
        let context = ReaderContext(
            home: home, machine: machine,
            matcher: ProjectMatcher(projects, codeFolders: candidate.codeFolderList, home: home),
            me: me, timeZone: calendar.timeZone, sources: candidate.perMac
        )
        let specs = DefaultReaders.specs(sources: candidate)
        return await Task.detached(priority: .utility) { () -> SourcesTestReport in
            var rows: [SourcesTestRow] = []
            for spec in specs {
                do {
                    let result = try spec.reader.read(interval, context: context)
                    let projects = Array(Set(result.evidence.compactMap(\.project))).sorted()
                    rows.append(SourcesTestRow(
                        name: spec.name, note: result.note,
                        filesMatched: result.stats?.filesMatched ?? result.evidence.count,
                        timedEntries: result.stats?.timedEntries ?? result.evidence.count,
                        projects: projects,
                        skipped: result.stats?.skipped ?? result.warnings,
                        error: nil
                    ))
                } catch let error as ReaderError {
                    let message: String
                    switch error {
                    case .notInstalled: message = "Not installed"
                    case .needsFullDiskAccess: message = "Needs Full Disk Access"
                    }
                    rows.append(SourcesTestRow(name: spec.name, note: message, filesMatched: 0,
                                               timedEntries: 0, projects: [], skipped: [], error: message))
                } catch {
                    rows.append(SourcesTestRow(name: spec.name, note: "Could not be read",
                                               filesMatched: 0, timedEntries: 0, projects: [],
                                               skipped: [], error: "Could not be read"))
                }
            }
            return SourcesTestReport(rows: rows, days: count)
        }.value
    }

    // MARK: - Corrections and confirmations

    public func confirm(day: DayKey) async throws {
        if results[day] == nil { await refresh() }
        var result = results[day]
        if result == nil {
            result = try await calculate(days: [day]).first
        }
        guard let result, result.confirmedAt == nil else { return }
        try await store.confirm(result, at: clock.now)
        await refresh()
    }

    public func unconfirm(day: DayKey) async throws {
        try await store.unconfirm(day)
        await refresh()
    }

    public func correct(start: Date, end: Date, code: String?) async throws {
        guard end > start else { return }
        try await store.save(Correction(start: start, end: end, code: code))
        await refresh()
    }

    public func removeCorrection(id: UUID) async throws {
        try await store.deleteCorrection(id)
        await refresh()
    }

    // MARK: - Settings

    /// Pass the list the edit started from as `base`, so changes that arrived by sync since then survive.
    public func saveCodes(_ codes: [TimeCode], basedOn base: [TimeCode]? = nil,
                          renaming rename: (from: String, to: String)? = nil) async throws {
        if let rename {
            try await store.saveCodes(codes, basedOn: base, renaming: rename.from, to: rename.to)
        } else {
            try await store.saveCodes(codes, basedOn: base)
        }
        await refresh()
    }

    public func saveRules(_ rules: [Rule], basedOn base: [Rule]? = nil) async throws {
        try await store.saveRules(rules, basedOn: base)
        await refresh()
    }

    public func saveProjects(_ projects: [ProjectDefinition], basedOn base: [ProjectDefinition]? = nil,
                             renaming names: [String: String] = [:]) async throws {
        try await store.saveProjects(projects, basedOn: base, renaming: names)
        needsFullRead = true
        await refresh()
        scheduleFollowUpRead()
    }

    /// Saves a project and a code together, such as when adding a client.
    public func saveProjects(_ projects: [ProjectDefinition], codes: [TimeCode],
                             basedOn base: [ProjectDefinition]? = nil,
                             basedOnCodes baseCodes: [TimeCode]? = nil) async throws {
        try await store.saveProjectsAndCodes(projects, codes, basedOn: base, basedOnCodes: baseCodes)
        needsFullRead = true
        await refresh()
        scheduleFollowUpRead()
    }

    /// Totals by code before and after applying `rules` to `days`, without saving anything.
    public func preview(rules candidateRules: [Rule], days: [DayKey]) async throws -> RulePreview {
        let store = self.store
        let calendar = self.calendar
        let workdayWindow = workday.window
        return try await Task.detached(priority: .utility) { () -> RulePreview in
            let savedRules = try await store.rules()
            let codes = try await store.codes()
            let engine = Engine(calendar: calendar, workday: workdayWindow)
            var before: [String: TimeInterval] = [:]
            var after: [String: TimeInterval] = [:]
            for day in days {
                guard let interval = day.interval(calendar: calendar) else { continue }
                if let confirmed = try await store.confirmed(day) {
                    for (code, seconds) in confirmed.totals {
                        before[code, default: 0] += seconds
                        after[code, default: 0] += seconds
                    }
                    continue
                }
                let evidence = try await store.evidence(in: interval)
                let corrections = try await store.corrections(in: interval)
                let beforeResult = engine.result(for: day, evidence: evidence, rules: savedRules,
                                                 codes: codes, corrections: corrections)
                let afterResult = engine.result(for: day, evidence: evidence, rules: candidateRules,
                                                codes: codes, corrections: corrections)
                for (code, seconds) in beforeResult.totals { before[code, default: 0] += seconds }
                for (code, seconds) in afterResult.totals { after[code, default: 0] += seconds }
            }
            return RulePreview(days: days, before: before, after: after)
        }.value
    }

    /// The stored evidence behind an allocation, including this Mac's `localDetail`.
    public func evidence(for allocation: Allocation) async throws -> [Evidence] {
        guard !allocation.evidenceIDs.isEmpty else { return [] }
        let dayStart = calendar.startOfDay(for: allocation.start)
        let dayEnd = calendar.date(byAdding: .day, value: 1, to: dayStart)
            ?? allocation.end.addingTimeInterval(86_400)
        let interval = DateInterval(start: dayStart.addingTimeInterval(-86_400),
                                    end: dayEnd.addingTimeInterval(86_400))
        let wanted = Set(allocation.evidenceIDs)
        let found = try await store.evidence(in: interval).filter { wanted.contains($0.id) }
        return found.sorted { a, b in
            if a.start != b.start { return a.start < b.start }
            if a.end != b.end { return a.end < b.end }
            return a.id < b.id
        }
    }

    // MARK: - Sync

    private var hasServerSetting: Bool {
        !syncServerURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Syncs now if a server address and token are configured. Never throws; a failure is shown.
    @discardableResult
    public func syncNow() async -> Bool {
        guard !isSyncing else { return false }
        let raw = syncServerURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            syncStatus = .disabled
            return false
        }
        guard let server = URL(string: raw), let host = server.host, !host.isEmpty else {
            syncStatus = .failed("The sync server address is not valid")
            return false
        }
        let token: String
        do {
            guard let stored = try tokenStore.read(), !stored.isEmpty else {
                syncStatus = .disabled
                return false
            }
            token = stored
        } catch {
            syncStatus = .failed("Could not read the sync token")
            return false
        }
        isSyncing = true
        syncStatus = .syncing
        lastSyncAttempt = clock.now
        defer { isSyncing = false }
        do {
            let report = try await SyncClient(store: store, server: server, token: token).sync()
            let at = clock.now
            syncStatus = .succeeded(date: at, pushed: report.pushed, pulled: report.pulled)
            lastSyncAt = at
            defaults.set(at, forKey: AppSettings.lastSyncKey)
            return true
        } catch {
            syncStatus = .failed(Self.syncMessage(for: error))
            return false
        }
    }

    /// Syncs when 15 minutes have passed since the last attempt and sync is set up.
    public func syncIfDue() async {
        guard hasServerSetting else {
            if syncStatus == .idle || syncStatus == .disabled { syncStatus = .disabled }
            return
        }
        let now = clock.now
        if let last = lastSyncAttempt, now >= last, now.timeIntervalSince(last) < 15 * 60 { return }
        _ = await syncNow()
    }

    // MARK: - Messages

    private static func message(for error: Error) -> String {
        let text = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
        return String(text.prefix(200))
    }

    private static func syncMessage(for error: Error) -> String {
        guard let syncError = error as? SyncError else { return "Sync failed" }
        switch syncError {
        case .unauthorized: return "Sync sign-in was refused"
        case .unreachable: return "The sync server could not be reached"
        case .rejected(let message): return String(("The sync server refused it: " + message).prefix(200))
        case .badAddress: return "The sync server address is not valid"
        }
    }
}
