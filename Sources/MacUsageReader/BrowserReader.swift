import Foundation
import HoursCore
import SQLiteReader

public struct BrowserReader: EvidenceReader {
    public var name: String { "Browser history" }

    private static let chromeEpochOffset: Double = 11_644_473_600
    private static let collapseWindow: TimeInterval = 60

    private struct RawVisit {
        let date: Date
        let url: String
        let title: String
    }

    private struct MatchedVisit {
        let date: Date
        let url: String
        let title: String
        let project: String
    }

    private struct HistoryRead {
        var visits: [RawVisit] = []
        var skippedRows = 0
    }

    public init() {}

    public func read(_ interval: DateInterval, context: ReaderContext) throws -> ReaderResult {
        guard interval.duration > 0 else {
            return ReaderResult(evidence: [], note: "0 of 0 visits matched a project")
        }
        var raw: [RawVisit] = []
        var warnings: [String] = []
        // A refusal only fails the read if no browser could be read at all.
        var refusedPath: String?
        var readAny = false
        func refuse(_ browser: String, _ path: String) {
            refusedPath = refusedPath ?? path
            Self.appendUnique("\(browser) history needs Full Disk Access", to: &warnings)
        }
        let fileManager = FileManager.default
        let support = context.home.appendingPathComponent("Library/Application Support", isDirectory: true)
        let chromiumBrowsers: [(name: String, relative: String)] = [
            ("Chrome", "Google/Chrome"),
            ("Edge", "\u{004D}icrosoft Edge"),
            ("Brave", "BraveSoftware/Brave-Browser"),
            ("Arc", "Arc/User Data"),
        ]

        for browser in chromiumBrowsers {
            let base = support.appendingPathComponent(browser.relative, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: base.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                continue
            }
            let profiles: [URL]
            do {
                profiles = try fileManager.contentsOfDirectory(at: base, includingPropertiesForKeys: nil, options: [])
            } catch {
                if FileChecks.isRefusal(error) {
                    refuse(browser.name, base.path)
                } else {
                    Self.appendUnique("\(browser.name) history could not be read", to: &warnings)
                }
                continue
            }
            for profile in profiles.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                let history = profile.appendingPathComponent("History")
                switch FileChecks.access(history.path) {
                case .missing:
                    continue
                case .refused:
                    refuse(browser.name, history.path)
                    continue
                case .readable:
                    break
                }
                do {
                    let read = try readChromiumHistory(history, interval: interval)
                    readAny = true
                    raw.append(contentsOf: read.visits)
                    if read.skippedRows > 0 {
                        warnings.append("Skipped \(read.skippedRows) unreadable visit rows in \(browser.name) history")
                    }
                } catch let error as SQLiteReaderError {
                    switch error {
                    case .notFound:
                        continue
                    case .permissionDenied(let path):
                        refuse(browser.name, path)
                    case .unreadable:
                        Self.appendUnique("\(browser.name) history could not be read", to: &warnings)
                    }
                }
            }
        }

        let safari = context.home.appendingPathComponent("Library/Safari/History.db")
        var readSafari = false
        switch FileChecks.access(safari.path) {
        case .missing:
            break
        case .refused:
            refuse("Safari", safari.path)
        case .readable:
            readSafari = true
        }
        if readSafari {
            do {
                let read = try readSafariHistory(safari, interval: interval)
                readAny = true
                raw.append(contentsOf: read.visits)
                if read.skippedRows > 0 {
                    warnings.append("Skipped \(read.skippedRows) unreadable visit rows in Safari history")
                }
            } catch let error as SQLiteReaderError {
                switch error {
                case .notFound:
                    break
                case .permissionDenied(let path):
                    refuse("Safari", path)
                case .unreadable:
                    Self.appendUnique("Safari history could not be read", to: &warnings)
                }
            }
        }

        if let refusedPath, !readAny { throw ReaderError.needsFullDiskAccess(refusedPath) }

        let total = raw.count
        let matched: [MatchedVisit] = raw.compactMap { visit in
            let text = visit.title + " " + Self.withoutQueryOrFragment(visit.url)
            guard let project = context.matcher.project(in: text) else { return nil }
            return MatchedVisit(date: visit.date, url: visit.url, title: visit.title, project: project)
        }.sorted { lhs, rhs in
            if lhs.date != rhs.date { return lhs.date < rhs.date }
            if lhs.url != rhs.url { return lhs.url < rhs.url }
            if lhs.project != rhs.project { return lhs.project < rhs.project }
            return lhs.title < rhs.title
        }

        var lastByURL: [String: Date] = [:]
        var evidence: [Evidence] = []
        for visit in matched {
            if let last = lastByURL[visit.url],
               visit.date.timeIntervalSince(last) < Self.collapseWindow {
                continue
            }
            lastByURL[visit.url] = visit.date
            let detail = visit.title.isEmpty ? nil : String(visit.title.prefix(80))
            let id = Evidence.id(.webVisit, context.machine, visit.url, evidenceTimeKey(visit.date))
            evidence.append(Evidence(id: id, kind: .webVisit, start: visit.date, project: visit.project,
                                     machine: context.machine, localDetail: detail))
        }
        return ReaderResult(evidence: evidence,
                            note: "\(evidence.count) of \(total) visits matched a project",
                            warnings: warnings)
    }

    private func readChromiumHistory(_ url: URL, interval: DateInterval) throws -> HistoryRead {
        let store = try SQLiteReader(path: url, opening: .snapshot)
        let start = (interval.start.timeIntervalSince1970 + Self.chromeEpochOffset) * 1_000_000
        let end = (interval.end.timeIntervalSince1970 + Self.chromeEpochOffset) * 1_000_000
        let sql = """
            SELECT v.visit_time, u.url, u.title
            FROM visits v
            JOIN urls u ON u.id = v.url
            WHERE v.visit_time >= ? AND v.visit_time < ?
            ORDER BY v.visit_time
            """
        var read = HistoryRead()
        try store.query(sql, [.real(start), .real(end)]) { row in
            guard let micros = row[0].double, micros.isFinite,
                  let url = row[1].nonEmptyString else {
                read.skippedRows += 1
                return
            }
            let unix = micros / 1_000_000 - Self.chromeEpochOffset
            guard unix.isFinite else {
                read.skippedRows += 1
                return
            }
            let date = Date(timeIntervalSince1970: unix)
            guard date >= interval.start, date < interval.end else { return }
            read.visits.append(RawVisit(date: date, url: url, title: row[2].decodedString ?? ""))
        }
        return read
    }

    private func readSafariHistory(_ url: URL, interval: DateInterval) throws -> HistoryRead {
        let store = try SQLiteReader(path: url, opening: .snapshot)
        let start = interval.start.timeIntervalSinceReferenceDate
        let end = interval.end.timeIntervalSinceReferenceDate
        let sql = """
            SELECT v.visit_time, i.url, v.title
            FROM history_visits v
            JOIN history_items i ON i.id = v.history_item
            WHERE v.visit_time >= ? AND v.visit_time < ?
            ORDER BY v.visit_time
            """
        var read = HistoryRead()
        try store.query(sql, [.real(start), .real(end)]) { row in
            guard let seconds = row[0].double, seconds.isFinite,
                  let url = row[1].nonEmptyString else {
                read.skippedRows += 1
                return
            }
            let date = Date(timeIntervalSinceReferenceDate: seconds)
            guard date >= interval.start, date < interval.end else { return }
            read.visits.append(RawVisit(date: date, url: url, title: row[2].decodedString ?? ""))
        }
        return read
    }

    /// The URL without its query or fragment, so patterns only see the page itself.
    private static func withoutQueryOrFragment(_ url: String) -> String {
        if let cut = url.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            return String(url[..<cut])
        }
        return url
    }

    private static func appendUnique(_ warning: String, to warnings: inout [String]) {
        if !warnings.contains(warning) { warnings.append(warning) }
    }
}
