import Foundation
import HoursApp
import HoursCore
import HoursStore
import XCTest

final class CollectorTests: XCTestCase {
    private let interval = DateInterval(start: Date(timeIntervalSince1970: 1_798_000_000), duration: 86_400)

    private func item(_ id: String, _ kind: Evidence.Kind) -> Evidence {
        Evidence(id: id, kind: kind, start: interval.start.addingTimeInterval(3600), project: "P", machine: "TestMac")
    }

    /// Runs readers A and B, which share `.commit`, and C, which has `.call` to itself.
    private func ids(after failure: (any Error & Sendable)?) async throws -> Set<String> {
        let store = try HoursStore(url: URL(fileURLWithPath: ":memory:"), machine: "TestMac")
        try await store.replaceEvidence([item("a-old", .commit), item("b-old", .commit), item("c-old", .call),
                                         item("file", .fileEdit)],
                                        kinds: [.commit, .call, .fileEdit], in: interval)
        let new = [item("a-new", .commit)]
        let a = FakeReader(name: "A") { _, _ in ReaderResult(evidence: new, note: "") }
        let b = FakeReader(name: "B") { _, _ in
            if let failure { throw failure }
            return ReaderResult(evidence: [], note: "")
        }
        let c = FakeReader(name: "C") { _, _ in ReaderResult(evidence: [], note: "") }
        let specs = [ReaderSpec(reader: a, kinds: [.commit]), ReaderSpec(reader: b, kinds: [.commit]),
                     ReaderSpec(reader: c, kinds: [.call])]
        let context = ReaderContext(home: FileManager.default.temporaryDirectory, machine: "TestMac",
                                    me: ["x"])
        let report = await Collector().run(specs: specs, interval: interval, context: context, store: store, now: Date())
        XCTAssertEqual(report?.outcomes.count, 3)
        XCTAssertNil(report?.storeError)
        return Set(try await store.evidence(in: interval).map(\.id))
    }

    func testAFailedReaderKeepsWhatItsGroupStoredBefore() async throws {
        let kept = try await ids(after: FakeError(message: "broken"))
        XCTAssertEqual(kept, ["a-new", "a-old", "b-old", "file"])
        let noAccess = try await ids(after: ReaderError.needsFullDiskAccess("/x"))
        XCTAssertEqual(noAccess, ["a-new", "a-old", "b-old", "file"])
    }

    func testEvidenceThatIsGoneIsRemovedWhenEveryReaderWorked() async throws {
        let replaced = try await ids(after: nil)
        XCTAssertEqual(replaced, ["a-new", "file"])
        let notInstalled = try await ids(after: ReaderError.notInstalled("x"))
        XCTAssertEqual(notInstalled, ["a-new", "file"])
    }
}
