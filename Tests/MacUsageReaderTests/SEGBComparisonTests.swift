import AppUsage
import HoursCore
import XCTest
@testable import MacUsageReader

/// A second, minimal SEGB v2 reader written independently, compared
/// with the vendored library on the same generated files.
final class SEGBComparisonTests: MacUsageTestCase {
    private struct MiniEvent: Equatable {
        let time: Double
        let app: String
        let starting: Bool
    }

    // MARK: - Minimal independent decoder

    private static func varint(_ bytes: [UInt8], _ index: inout Int) -> Int? {
        var n = 0
        var shift = 0
        while true {
            guard index < bytes.count, shift < 64 else { return nil }
            let c = Int(bytes[index])
            index += 1
            n |= (c & 127) << shift
            if c < 128 { return n }
            shift += 7
        }
    }

    private enum PB {
        case int(Int)
        case double(Double)
        case bytes([UInt8])
    }

    private static func protobuf(_ bytes: [UInt8]) -> [Int: PB]? {
        var out: [Int: PB] = [:]
        var i = 0
        while i < bytes.count {
            guard let key = varint(bytes, &i) else { return nil }
            let field = key >> 3
            let wire = key & 7
            switch wire {
            case 0:
                guard let value = varint(bytes, &i) else { return nil }
                out[field] = .int(value)
            case 1:
                guard i + 8 <= bytes.count else { return nil }
                var bits: UInt64 = 0
                for shift in 0..<8 { bits |= UInt64(bytes[i + shift]) << (8 * UInt64(shift)) }
                i += 8
                out[field] = .double(Double(bitPattern: bits))
            case 2:
                guard let length = varint(bytes, &i), length >= 0, i + length <= bytes.count else { return nil }
                out[field] = .bytes(Array(bytes[i..<(i + length)]))
                i += length
            case 5:
                guard i + 4 <= bytes.count else { return nil }
                i += 4
            default:
                return nil
            }
        }
        return out
    }

    private static func crc32(_ bytes: [UInt8]) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in bytes {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static func littleUInt32(_ bytes: [UInt8], _ offset: Int) -> Int {
        Int(bytes[offset]) | Int(bytes[offset + 1]) << 8 | Int(bytes[offset + 2]) << 16 | Int(bytes[offset + 3]) << 24
    }

    private static func littleInt32(_ bytes: [UInt8], _ offset: Int) -> Int32 {
        Int32(bitPattern: UInt32(littleUInt32(bytes, offset)))
    }

    private static func segbLiveEvents(_ data: Data) -> [MiniEvent] {
        let b = [UInt8](data)
        guard b.count >= 8, Array(b[0..<4]) == Array("SEGB".utf8) else { return [] }
        let count = Int(littleInt32(b, 4))
        guard count > 0 else { return [] }
        var trailer: [(end: Int32, state: Int32, ts: Double)] = []
        for n in 1...count {
            let low = b.count - 16 * n
            let high = b.count - 16 * (n - 1)
            if low >= 0, high - low == 16 {
                var bits: UInt64 = 0
                for shift in 0..<8 { bits |= UInt64(b[low + 8 + shift]) << (8 * UInt64(shift)) }
                trailer.append((littleInt32(b, low), littleInt32(b, low + 4), Double(bitPattern: bits)))
            }
        }
        trailer.sort { $0.end < $1.end }
        var start = 32
        var events: [MiniEvent] = []
        for entry in trailer {
            let stop = 32 + Int(entry.end)
            guard stop > start, stop <= b.count else { continue }
            let rec = Array(b[start..<stop])
            let pad = (4 - (stop % 4)) % 4
            start = stop + pad
            guard entry.state == 1, rec.count >= 8 else { continue }
            let storedCRC = UInt32(truncatingIfNeeded: littleUInt32(rec, 0))
            let body = Array(rec[8...])
            for cut in 0..<4 {
                let end = cut == 0 ? body.count : max(0, body.count - cut)
                let payload = Array(body.prefix(end))
                if crc32(payload) == storedCRC {
                    if let fields = protobuf(payload),
                       case .double(let time)? = fields[2],
                       case .bytes(let appBytes)? = fields[3] {
                        let starting: Int
                        if case .int(let value)? = fields[1] { starting = value } else { starting = 0 }
                        events.append(MiniEvent(time: time, app: String(decoding: appBytes, as: UTF8.self),
                                               starting: starting == 1))
                    }
                    break
                }
            }
        }
        return events.sorted { lhs, rhs in
            lhs.time != rhs.time ? lhs.time < rhs.time : lhs.app < rhs.app
        }
    }

    private static func libraryLiveEvents(_ data: Data) -> [MiniEvent] {
        SEGBParser.records(in: data)
            .filter { $0.state == .written && $0.checksumMatches }
            .compactMap { record in
                guard let event = ScreenTimeDecoding.event(from: record.payload) else { return nil }
                return MiniEvent(time: event.date.timeIntervalSince1970, app: event.bundleID,
                                 starting: event.starting)
            }
            .sorted { lhs, rhs in
                lhs.time != rhs.time ? lhs.time < rhs.time : lhs.app < rhs.app
            }
    }

    // MARK: - Tests

    func testMinimalDecoderMatchesTheLibraryOnGeneratedFiles() throws {
        let valid = SEGBWriter.file([
            (.written, at(9).timeIntervalSinceReferenceDate,
             SEGBWriter.screenTimePayload(bundleID: "com.example.Editor", date: at(9), starting: true)),
            (.deleted, at(9.1).timeIntervalSinceReferenceDate,
             SEGBWriter.screenTimePayload(bundleID: "com.example.Pruned", date: at(9.1), starting: true)),
            (.written, at(9.2).timeIntervalSinceReferenceDate,
             SEGBWriter.screenTimePayload(bundleID: "com.example.Editor", date: at(9.2), starting: false)),
            (.marker, at(9.3).timeIntervalSinceReferenceDate, Data([0x08, 0x01])),
            (.written, at(10).timeIntervalSinceReferenceDate,
             SEGBWriter.screenTimePayload(bundleID: "com.example.Chat", date: at(10), starting: true)),
        ])
        let ours = Self.segbLiveEvents(valid)
        let library = Self.libraryLiveEvents(valid)
        XCTAssertEqual(ours, library)
        XCTAssertEqual(ours.map(\.app), ["com.example.Editor", "com.example.Editor", "com.example.Chat"])
        XCTAssertFalse(ours.contains { $0.app == "com.example.Pruned" })
    }

    func testMinimalDecoderAndLibraryBothRejectABadChecksum() throws {
        var bad = SEGBWriter.file([
            (.written, at(9).timeIntervalSinceReferenceDate,
             SEGBWriter.screenTimePayload(bundleID: "com.example.Editor", date: at(9), starting: true)),
        ])
        bad[0x20 + 8] ^= 0xFF
        XCTAssertFalse(SEGBParser.records(in: bad).first?.checksumMatches ?? true)
        XCTAssertTrue(Self.segbLiveEvents(bad).isEmpty)
        XCTAssertTrue(Self.libraryLiveEvents(bad).isEmpty)
    }

    func testMinimalDecoderAndLibraryBothHandleATruncatedFile() throws {
        let file = SEGBWriter.file([
            (.written, at(9).timeIntervalSinceReferenceDate,
             SEGBWriter.screenTimePayload(bundleID: "com.example.Editor", date: at(9), starting: true)),
        ])
        let truncated = Data(file.prefix(40))
        XCTAssertEqual(Self.segbLiveEvents(truncated), Self.libraryLiveEvents(truncated))
        XCTAssertTrue(Self.segbLiveEvents(truncated).isEmpty)
        XCTAssertTrue(Self.libraryLiveEvents(truncated).isEmpty)
        XCTAssertTrue(Self.segbLiveEvents(Data()).isEmpty)
        XCTAssertTrue(Self.libraryLiveEvents(Data()).isEmpty)
        XCTAssertTrue(Self.segbLiveEvents(Data("not a segb file at all, no.......".utf8)).isEmpty)
        XCTAssertTrue(Self.libraryLiveEvents(Data("not a segb file at all, no.......".utf8)).isEmpty)
    }

    func testReaderAgreesWithTheMinimalDecoderOnGeneratedBiomeFile() throws {
        let fixture = try makeFixture()
        let entries: [(state: SEGBEntryState, stamp: Double, payload: Data)] = [
            (.written, at(9).timeIntervalSinceReferenceDate,
             SEGBWriter.screenTimePayload(bundleID: "com.example.Editor", date: at(9), starting: true)),
            (.deleted, at(9.1).timeIntervalSinceReferenceDate,
             SEGBWriter.screenTimePayload(bundleID: "com.example.Pruned", date: at(9.1), starting: true)),
            (.written, at(9.5).timeIntervalSinceReferenceDate,
             SEGBWriter.screenTimePayload(bundleID: "com.example.Editor", date: at(9.5), starting: false)),
        ]
        let url = try fixture.writeBiome(entries: entries)
        let data = try Data(contentsOf: url)
        XCTAssertEqual(Self.segbLiveEvents(data), Self.libraryLiveEvents(data))
        let result = try AppUsageReader().read(DateInterval(start: at(8), end: at(10)),
                                               context: testContext(home: fixture.home))
        let focus = result.evidence.filter { $0.app != Evidence.usageRecorded }
        XCTAssertEqual(focus.count, 1)
        XCTAssertEqual(focus.first?.app, "com.example.Editor")
    }
}
