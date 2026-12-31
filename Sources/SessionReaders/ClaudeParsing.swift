import Darwin
import Foundation

/// The fields ClaudeReader needs from one transcript line.
struct ClaudeFields {
    enum Kind { case other, user, assistant }

    var kind: Kind = .other
    var timestamp: String?
    var cwd: String?
    var uuid: String?
    var isSidechain = false
    var isMeta = false
    var hasOriginKey = false
    var originRange: Range<Int>?
    var messageRange: Range<Int>?
}

/// A small JSON scanner for Claude transcript lines. It validates the whole line while only
/// decoding the top-level fields the reader uses; large tool output is skipped with `memchr`.
private struct JSONScanner {
    let base: UnsafePointer<UInt8>
    let limit: Int
    var i: Int

    init(base: UnsafePointer<UInt8>, limit: Int, start: Int = 0) {
        self.base = base
        self.limit = limit
        self.i = start
    }

    mutating func skipWS() {
        while i < limit {
            let b = base[i]
            if b == 0x20 || b == 0x0A || b == 0x0D || b == 0x09 { i += 1 } else { return }
        }
    }

    /// Scans a JSON string, returning the byte range of its contents (without the quotes).
    mutating func parseStringRange() -> (start: Int, end: Int)? {
        guard i < limit, base[i] == 0x22 else { return nil }
        i += 1
        let start = i
        while i < limit {
            let remaining = limit - i
            guard let quoteRaw = memchr(base + i, 0x22, remaining) else { return nil }
            let quotePointer = quoteRaw.assumingMemoryBound(to: UInt8.self)
            let quote = Int(bitPattern: quotePointer) - Int(bitPattern: base)
            let segment = quote - i
            if segment > 0, let slashRaw = memchr(base + i, 0x5C, segment) {
                let slashPointer = slashRaw.assumingMemoryBound(to: UInt8.self)
                let slash = Int(bitPattern: slashPointer) - Int(bitPattern: base)
                i = slash + 1
                guard i < limit else { return nil }
                let escape = base[i]
                switch escape {
                case 0x22, 0x5C, 0x2F, 0x62, 0x66, 0x6E, 0x72, 0x74:
                    i += 1
                case 0x75:
                    guard i + 4 < limit else { return nil }
                    for offset in 1...4 {
                        let hex = base[i + offset]
                        let isHex = (hex >= 0x30 && hex <= 0x39)
                            || (hex >= 0x41 && hex <= 0x46)
                            || (hex >= 0x61 && hex <= 0x66)
                        if !isHex { return nil }
                    }
                    i += 5
                default:
                    return nil
                }
            } else {
                i = quote + 1
                return (start, quote)
            }
        }
        return nil
    }

    mutating func skipValue(depth: Int = 0) -> Bool {
        guard depth < 256 else { return false }
        skipWS()
        guard i < limit else { return false }
        switch base[i] {
        case 0x22:
            return parseStringRange() != nil
        case 0x7B:
            i += 1
            skipWS()
            if i < limit, base[i] == 0x7D {
                i += 1
                return true
            }
            while true {
                skipWS()
                guard parseStringRange() != nil else { return false }
                skipWS()
                guard i < limit, base[i] == 0x3A else { return false }
                i += 1
                guard skipValue(depth: depth + 1) else { return false }
                skipWS()
                guard i < limit else { return false }
                let next = base[i]
                if next == 0x2C {
                    i += 1
                    continue
                }
                if next == 0x7D {
                    i += 1
                    return true
                }
                return false
            }
        case 0x5B:
            i += 1
            skipWS()
            if i < limit, base[i] == 0x5D {
                i += 1
                return true
            }
            while true {
                guard skipValue(depth: depth + 1) else { return false }
                skipWS()
                guard i < limit else { return false }
                let next = base[i]
                if next == 0x2C {
                    i += 1
                    continue
                }
                if next == 0x5D {
                    i += 1
                    return true
                }
                return false
            }
        case 0x74:
            return consumeLiteral(Self.trueBytes)
        case 0x66:
            return consumeLiteral(Self.falseBytes)
        case 0x6E:
            return consumeLiteral(Self.nullBytes)
        default:
            return skipNumber()
        }
    }

    private mutating func consumeLiteral(_ bytes: [UInt8]) -> Bool {
        let length = bytes.count
        guard i + length <= limit else { return false }
        for offset in 0..<length where base[i + offset] != bytes[offset] {
            return false
        }
        i += length
        return true
    }

    private mutating func skipNumber() -> Bool {
        guard i < limit else { return false }
        if base[i] == 0x2D {
            i += 1
            guard i < limit else { return false }
        }
        if base[i] == 0x30 {
            i += 1
        } else if base[i] >= 0x31, base[i] <= 0x39 {
            i += 1
            while i < limit, base[i] >= 0x30, base[i] <= 0x39 { i += 1 }
        } else {
            return false
        }
        if i < limit, base[i] == 0x2E {
            i += 1
            guard i < limit, base[i] >= 0x30, base[i] <= 0x39 else { return false }
            while i < limit, base[i] >= 0x30, base[i] <= 0x39 { i += 1 }
        }
        if i < limit, base[i] == 0x65 || base[i] == 0x45 {
            i += 1
            if i < limit, base[i] == 0x2B || base[i] == 0x2D { i += 1 }
            guard i < limit, base[i] >= 0x30, base[i] <= 0x39 else { return false }
            while i < limit, base[i] >= 0x30, base[i] <= 0x39 { i += 1 }
        }
        return true
    }

    mutating func parseClaudeLine() -> ClaudeFields? {
        skipWS()
        guard i < limit, base[i] == 0x7B else { return nil }
        i += 1
        skipWS()
        var fields = ClaudeFields()
        if i < limit, base[i] == 0x7D {
            i += 1
            skipWS()
            return i == limit ? fields : nil
        }
        while true {
            skipWS()
            guard let key = parseStringRange() else { return nil }
            skipWS()
            guard i < limit, base[i] == 0x3A else { return nil }
            i += 1
            skipWS()
            guard i < limit else { return nil }
            switch keyKind(key.start, key.end) {
            case .type:
                if base[i] == 0x22, let value = parseStringRange() {
                    let text = ClaudeLineParser.decodeString(base, value.start, value.end)
                    if text == "user" { fields.kind = .user }
                    else if text == "assistant" { fields.kind = .assistant }
                    else { fields.kind = .other }
                } else {
                    guard skipValue() else { return nil }
                    fields.kind = .other
                }
            case .timestamp:
                if base[i] == 0x22, let value = parseStringRange() {
                    fields.timestamp = ClaudeLineParser.decodeString(base, value.start, value.end)
                } else {
                    let start = i
                    guard skipValue() else { return nil }
                    let first = base[start]
                    if first != 0x7B, first != 0x5B, first != 0x74, first != 0x66, first != 0x6E {
                        fields.timestamp = String(
                            decoding: UnsafeBufferPointer(start: base + start, count: i - start),
                            as: UTF8.self
                        )
                    }
                }
            case .cwd:
                if base[i] == 0x22, let value = parseStringRange() {
                    fields.cwd = ClaudeLineParser.decodeString(base, value.start, value.end)
                } else {
                    guard skipValue() else { return nil }
                }
            case .uuid:
                if base[i] == 0x22, let value = parseStringRange() {
                    fields.uuid = ClaudeLineParser.decodeString(base, value.start, value.end)
                } else {
                    guard skipValue() else { return nil }
                }
            case .isSidechain:
                guard let value = parseBool() else { return nil }
                fields.isSidechain = value
            case .isMeta:
                guard let value = parseBool() else { return nil }
                fields.isMeta = value
            case .origin:
                if base[i] == 0x6E {
                    guard skipValue() else { return nil }
                    fields.hasOriginKey = false
                    fields.originRange = nil
                } else {
                    let start = i
                    guard skipValue() else { return nil }
                    fields.hasOriginKey = true
                    fields.originRange = start..<i
                }
            case .message:
                let start = i
                guard skipValue() else { return nil }
                fields.messageRange = start..<i
            case .other:
                guard skipValue() else { return nil }
            }
            skipWS()
            guard i < limit else { return nil }
            let next = base[i]
            if next == 0x2C {
                i += 1
                continue
            }
            if next == 0x7D {
                i += 1
                break
            }
            return nil
        }
        skipWS()
        return i == limit ? fields : nil
    }

    private mutating func parseBool() -> Bool? {
        if base[i] == 0x74 {
            return consumeLiteral(Self.trueBytes) ? true : nil
        }
        if base[i] == 0x66 {
            return consumeLiteral(Self.falseBytes) ? false : nil
        }
        guard skipValue() else { return nil }
        return false
    }

    private enum Key { case type, timestamp, cwd, uuid, isSidechain, isMeta, origin, message, other }

    private func keyKind(_ start: Int, _ end: Int) -> Key {
        let length = end - start
        if memchr(base + start, 0x5C, length) == nil {
            switch length {
            case 3:
                if base[start] == 0x63, base[start + 1] == 0x77, base[start + 2] == 0x64 { return .cwd }
            case 4:
                if base[start] == 0x74, base[start + 1] == 0x79, base[start + 2] == 0x70, base[start + 3] == 0x65 { return .type }
                if base[start] == 0x75, base[start + 1] == 0x75, base[start + 2] == 0x69, base[start + 3] == 0x64 { return .uuid }
            case 6:
                if bytesEqual(start, length, Self.originBytes) { return .origin }
                if bytesEqual(start, length, Self.isMetaBytes) { return .isMeta }
            case 7:
                if bytesEqual(start, length, Self.messageBytes) { return .message }
            case 9:
                if bytesEqual(start, length, Self.timestampBytes) { return .timestamp }
            case 11:
                if bytesEqual(start, length, Self.isSidechainBytes) { return .isSidechain }
            default:
                break
            }
            return .other
        }
        let decoded = ClaudeLineParser.decodeString(base, start, end)
        switch decoded {
        case "type": return .type
        case "timestamp": return .timestamp
        case "cwd": return .cwd
        case "uuid": return .uuid
        case "isSidechain": return .isSidechain
        case "isMeta": return .isMeta
        case "origin": return .origin
        case "message": return .message
        default: return .other
        }
    }

    private func bytesEqual(_ start: Int, _ length: Int, _ literal: [UInt8]) -> Bool {
        guard length == literal.count else { return false }
        for offset in 0..<length where base[start + offset] != literal[offset] { return false }
        return true
    }

    private static let trueBytes: [UInt8] = Array("true".utf8)
    private static let falseBytes: [UInt8] = Array("false".utf8)
    private static let nullBytes: [UInt8] = Array("null".utf8)
    private static let originBytes: [UInt8] = Array("origin".utf8)
    private static let isMetaBytes: [UInt8] = Array("isMeta".utf8)
    private static let messageBytes: [UInt8] = Array("message".utf8)
    private static let timestampBytes: [UInt8] = Array("timestamp".utf8)
    private static let isSidechainBytes: [UInt8] = Array("isSidechain".utf8)
}

/// Fast parsing of Claude transcript files.
enum ClaudeLineParser {
    static func parse(_ line: ByteLine) -> ClaudeFields? {
        guard !line.isBlank else { return nil }
        var scanner = JSONScanner(base: line.base, limit: line.count)
        return scanner.parseClaudeLine()
    }

    /// Whether any valid user line in the file has a non-null `origin` key.
    static func hasOrigin(in buffer: UnsafeBufferPointer<UInt8>) -> Bool {
        guard let base = buffer.baseAddress, buffer.count > 0 else { return false }
        let count = buffer.count
        var search = 0
        while search < count {
            guard let quoteRaw = memchr(base + search, 0x22, count - search) else { return false }
            let quotePointer = quoteRaw.assumingMemoryBound(to: UInt8.self)
            let index = Int(bitPattern: quotePointer) - Int(bitPattern: base)
            if index + 8 <= count,
               base[index + 1] == 0x6F, base[index + 2] == 0x72, base[index + 3] == 0x69,
               base[index + 4] == 0x67, base[index + 5] == 0x69, base[index + 6] == 0x6E,
               base[index + 7] == 0x22 {
                var lineStart = index
                while lineStart > 0, base[lineStart - 1] != 0x0A { lineStart -= 1 }
                let lineEnd: Int
                if let newlineRaw = memchr(base + index, 0x0A, count - index) {
                    let newlinePointer = newlineRaw.assumingMemoryBound(to: UInt8.self)
                    lineEnd = Int(bitPattern: newlinePointer) - Int(bitPattern: base)
                } else {
                    lineEnd = count
                }
                var trimmedEnd = lineEnd
                if trimmedEnd > lineStart, base[trimmedEnd - 1] == 0x0D { trimmedEnd -= 1 }
                let line = ByteLine(base: base + lineStart, count: trimmedEnd - lineStart)
                if !line.isBlank, let fields = parse(line), fields.kind == .user, fields.hasOriginKey {
                    return true
                }
                search = max(index + 1, lineEnd + 1)
            } else {
                search = index + 1
            }
        }
        return false
    }

    static func originKind(base: UnsafePointer<UInt8>, range: Range<Int>) -> String? {
        var scanner = JSONScanner(base: base, limit: range.upperBound, start: range.lowerBound)
        scanner.skipWS()
        guard scanner.i < scanner.limit, scanner.base[scanner.i] == 0x7B else { return nil }
        scanner.i += 1
        scanner.skipWS()
        if scanner.i < scanner.limit, scanner.base[scanner.i] == 0x7D { return nil }
        var result: String?
        while true {
            scanner.skipWS()
            guard let key = scanner.parseStringRange() else { return result }
            scanner.skipWS()
            guard scanner.i < scanner.limit, scanner.base[scanner.i] == 0x3A else { return result }
            scanner.i += 1
            scanner.skipWS()
            if keyEquals(base, key.start, key.end, "kind") {
                if scanner.i < scanner.limit, scanner.base[scanner.i] == 0x22,
                   let value = scanner.parseStringRange() {
                    result = ClaudeLineParser.decodeString(base, value.start, value.end)
                } else {
                    guard scanner.skipValue() else { return result }
                }
            } else {
                guard scanner.skipValue() else { return result }
            }
            scanner.skipWS()
            guard scanner.i < scanner.limit else { return result }
            let next = scanner.base[scanner.i]
            if next == 0x2C {
                scanner.i += 1
                continue
            }
            if next == 0x7D {
                scanner.i += 1
                return result
            }
            return result
        }
    }

    static func messageText(base: UnsafePointer<UInt8>, range: Range<Int>?) -> String? {
        guard let range else { return nil }
        var scanner = JSONScanner(base: base, limit: range.upperBound, start: range.lowerBound)
        scanner.skipWS()
        guard scanner.i < scanner.limit, scanner.base[scanner.i] == 0x7B else { return nil }
        scanner.i += 1
        scanner.skipWS()
        var contentRange: Range<Int>?
        if scanner.i < scanner.limit, scanner.base[scanner.i] == 0x7D { return nil }
        while true {
            scanner.skipWS()
            guard let key = scanner.parseStringRange() else { return nil }
            scanner.skipWS()
            guard scanner.i < scanner.limit, scanner.base[scanner.i] == 0x3A else { return nil }
            scanner.i += 1
            scanner.skipWS()
            if keyEquals(base, key.start, key.end, "content") {
                let start = scanner.i
                guard scanner.skipValue() else { return nil }
                contentRange = start..<scanner.i
            } else {
                guard scanner.skipValue() else { return nil }
            }
            scanner.skipWS()
            guard scanner.i < scanner.limit else { return nil }
            let next = scanner.base[scanner.i]
            if next == 0x2C {
                scanner.i += 1
                continue
            }
            if next == 0x7D {
                scanner.i += 1
                break
            }
            return nil
        }
        guard let contentRange else { return nil }
        if base[contentRange.lowerBound] == 0x22 {
            return decodeString(base, contentRange.lowerBound + 1, contentRange.upperBound - 1)
        }
        if base[contentRange.lowerBound] == 0x5B {
            return contentArrayText(base: base, range: contentRange)
        }
        return nil
    }

    private static func contentArrayText(base: UnsafePointer<UInt8>, range: Range<Int>) -> String? {
        var scanner = JSONScanner(base: base, limit: range.upperBound, start: range.lowerBound)
        scanner.skipWS()
        guard scanner.i < scanner.limit, scanner.base[scanner.i] == 0x5B else { return nil }
        scanner.i += 1
        scanner.skipWS()
        if scanner.i < scanner.limit, scanner.base[scanner.i] == 0x5D { return nil }
        var texts: [String] = []
        while true {
            scanner.skipWS()
            guard scanner.i < scanner.limit, scanner.base[scanner.i] == 0x7B else { return nil }
            scanner.i += 1
            scanner.skipWS()
            var text: String?
            if scanner.i < scanner.limit, scanner.base[scanner.i] == 0x7D {
                scanner.i += 1
            } else {
                while true {
                    scanner.skipWS()
                    guard let key = scanner.parseStringRange() else { return nil }
                    scanner.skipWS()
                    guard scanner.i < scanner.limit, scanner.base[scanner.i] == 0x3A else { return nil }
                    scanner.i += 1
                    scanner.skipWS()
                    if keyEquals(base, key.start, key.end, "type") {
                        if scanner.i < scanner.limit, scanner.base[scanner.i] == 0x22,
                           let value = scanner.parseStringRange() {
                            if ClaudeLineParser.decodeString(base, value.start, value.end) == "tool_result" { return nil }
                        } else {
                            guard scanner.skipValue() else { return nil }
                        }
                    } else if keyEquals(base, key.start, key.end, "text") {
                        if scanner.i < scanner.limit, scanner.base[scanner.i] == 0x22,
                           let value = scanner.parseStringRange() {
                            text = ClaudeLineParser.decodeString(base, value.start, value.end)
                        } else {
                            guard scanner.skipValue() else { return nil }
                        }
                    } else {
                        guard scanner.skipValue() else { return nil }
                    }
                    scanner.skipWS()
                    guard scanner.i < scanner.limit else { return nil }
                    let next = scanner.base[scanner.i]
                    if next == 0x2C {
                        scanner.i += 1
                        continue
                    }
                    if next == 0x7D {
                        scanner.i += 1
                        break
                    }
                    return nil
                }
            }
            if let text { texts.append(text) }
            scanner.skipWS()
            guard scanner.i < scanner.limit else { return nil }
            let next = scanner.base[scanner.i]
            if next == 0x2C {
                scanner.i += 1
                continue
            }
            if next == 0x5D {
                scanner.i += 1
                break
            }
            return nil
        }
        let joined = texts.joined(separator: " ")
        return joined.isEmpty ? nil : joined
    }

    private static func keyEquals(_ base: UnsafePointer<UInt8>, _ start: Int, _ end: Int, _ literal: String) -> Bool {
        let length = end - start
        if length != literal.utf8.count { return false }
        var offset = 0
        for byte in literal.utf8 {
            if base[start + offset] != byte { return false }
            offset += 1
        }
        return true
    }

    static func decodeString(_ base: UnsafePointer<UInt8>, _ start: Int, _ end: Int) -> String {
        let length = end - start
        if length <= 0 { return "" }
        if memchr(base + start, 0x5C, length) == nil {
            return String(decoding: UnsafeBufferPointer(start: base + start, count: length), as: UTF8.self)
        }
        var output: [UInt8] = []
        output.reserveCapacity(length)
        var index = start
        while index < end {
            let byte = base[index]
            if byte != 0x5C {
                output.append(byte)
                index += 1
                continue
            }
            index += 1
            guard index < end else { break }
            let escape = base[index]
            index += 1
            switch escape {
            case 0x22: output.append(0x22)
            case 0x5C: output.append(0x5C)
            case 0x2F: output.append(0x2F)
            case 0x62: output.append(0x08)
            case 0x66: output.append(0x0C)
            case 0x6E: output.append(0x0A)
            case 0x72: output.append(0x0D)
            case 0x74: output.append(0x09)
            case 0x75:
                guard index + 4 <= end else { break }
                let first = parseHex4(base, index)
                index += 4
                var unit = UInt32(first)
                if first >= 0xD800, first <= 0xDBFF,
                   index + 6 <= end, base[index] == 0x5C, base[index + 1] == 0x75 {
                    let low = parseHex4(base, index + 2)
                    if low >= 0xDC00, low <= 0xDFFF {
                        unit = 0x10000 + ((UInt32(first) - 0xD800) << 10) + (UInt32(low) - 0xDC00)
                        index += 6
                    }
                }
                if let scalar = UnicodeScalar(unit) {
                    for byte in scalar.utf8 { output.append(byte) }
                }
            default:
                break
            }
        }
        return String(decoding: output, as: UTF8.self)
    }

    private static func parseHex4(_ base: UnsafePointer<UInt8>, _ start: Int) -> UInt16 {
        var value: UInt16 = 0
        for offset in 0..<4 {
            let byte = base[start + offset]
            let digit: UInt16
            if byte >= 0x30, byte <= 0x39 { digit = UInt16(byte - 0x30) }
            else if byte >= 0x41, byte <= 0x46 { digit = UInt16(byte - 0x41 + 10) }
            else if byte >= 0x61, byte <= 0x66 { digit = UInt16(byte - 0x61 + 10) }
            else { digit = 0 }
            value = (value << 4) | digit
        }
        return value
    }
}
