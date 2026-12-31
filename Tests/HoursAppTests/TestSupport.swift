import Foundation
import HoursApp
import HoursCore
import HoursStore
import SyncClient

func utcCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC") ?? .gmt
    calendar.firstWeekday = 2
    return calendar
}

func utcDate(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 0, _ minute: Int = 0,
             calendar: Calendar) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)) ?? Date()
}

final class TestClock: AppClock, @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ date: Date) { value = date }

    var now: Date {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func set(_ date: Date) {
        lock.lock()
        value = date
        lock.unlock()
    }

    func advance(_ seconds: TimeInterval) {
        lock.lock()
        value = value.addingTimeInterval(seconds)
        lock.unlock()
    }
}

struct FakeError: LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

final class FakeReader: EvidenceReader, @unchecked Sendable {
    let name: String
    private let lock = NSLock()
    private var handler: @Sendable (DateInterval, ReaderContext) throws -> ReaderResult
    private var recorded: [DateInterval] = []

    init(name: String, handler: @escaping @Sendable (DateInterval, ReaderContext) throws -> ReaderResult) {
        self.name = name
        self.handler = handler
    }

    func setHandler(_ handler: @escaping @Sendable (DateInterval, ReaderContext) throws -> ReaderResult) {
        lock.lock()
        self.handler = handler
        lock.unlock()
    }

    var callCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return recorded.count
    }

    var intervals: [DateInterval] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func read(_ interval: DateInterval, context: ReaderContext) throws -> ReaderResult {
        lock.lock()
        recorded.append(interval)
        let current = handler
        lock.unlock()
        return try current(interval, context)
    }
}

final class MemoryTokenStore: TokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var token: String?

    init(token: String? = nil) { self.token = token }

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

/// A synchronous gate a fake reader can block on, with an async wait for tests.
final class BlockingGate: @unchecked Sendable {
    private let condition = NSCondition()
    private var started = false
    private var released = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func enterAndWait() {
        condition.lock()
        started = true
        let pending = waiters
        waiters = []
        condition.broadcast()
        condition.unlock()
        for waiter in pending { waiter.resume() }
        condition.lock()
        while !released { condition.wait() }
        condition.unlock()
    }

    func waitUntilStarted() async {
        await withCheckedContinuation { continuation in
            condition.lock()
            if started {
                condition.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                condition.unlock()
            }
        }
    }

    func release() {
        condition.lock()
        released = true
        condition.broadcast()
        condition.unlock()
    }
}

@MainActor
final class TestRig {
    let root: URL
    let home: URL
    let defaults: UserDefaults
    let suiteName: String
    let clock: TestClock
    let calendar: Calendar
    let store: HoursStore
    let model: AppModel

    init(readers: [ReaderSpec]? = nil, now: Date, appVersion: String = "1.0",
         windowDays: Int = 14, seedStore: Bool = true, confirmedMe: Bool = true, completedSetup: Bool = true,
         identitySuggestion: @escaping () -> [String] = { ["Rivera"] }) async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("HoursAppTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let home = root.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        let suiteName = "HoursAppTests-\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            throw FakeError(message: "could not create test defaults")
        }
        let calendar = utcCalendar()
        let clock = TestClock(now)
        let store = try HoursStore(url: root.appendingPathComponent("hours.sqlite"), machine: "TestMac")
        if seedStore { try await TestSetup.seed(store) }
        defaults.set(completedSetup, forKey: AppSettings.setupCompleteKey)
        if confirmedMe { defaults.set(["Rivera"], forKey: AppSettings.meKey) }
        let model = AppModel(store: store, readers: readers, clock: clock, defaults: defaults,
                             calendar: calendar, home: home, machine: "TestMac",
                             identitySuggestion: identitySuggestion,
                             tokenStore: MemoryTokenStore(), appVersion: appVersion, windowDays: windowDays)
        self.root = root
        self.home = home
        self.defaults = defaults
        self.suiteName = suiteName
        self.calendar = calendar
        self.clock = clock
        self.store = store
        self.model = model
    }

    func commit(_ id: String, at date: Date, project: String = "ORCH", detail: String? = nil) -> Evidence {
        Evidence(id: id, kind: .commit, start: date, project: project, machine: "TestMac",
                 localDetail: detail)
    }

    func cleanup() {
        defaults.removePersistentDomain(forName: suiteName)
        try? FileManager.default.removeItem(at: root)
    }
}
