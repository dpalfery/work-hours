import Foundation

/// A short stable key for a moment, used in per-Mac evidence IDs.
func evidenceTimeKey(_ date: Date) -> String {
    String(Int64((date.timeIntervalSince1970 * 1_000).rounded()))
}
