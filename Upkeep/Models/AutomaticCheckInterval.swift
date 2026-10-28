import Foundation

/// How long Upkeep waits after a finished check, manual or automatic, before it
/// checks again on its own. Chosen in Settings, in minutes.
enum AutomaticCheckInterval {
    static let defaultsKey = "automaticCheckIntervalMinutes"
    static let defaultMinutes = 10
    /// At least five minutes, so frequent checks don't use up GitHub's request quota.
    static let range = 5...1440

    static func clamped(_ minutes: Int) -> Int {
        min(max(minutes, range.lowerBound), range.upperBound)
    }

    /// Seconds until the next automatic check; zero when one is due now.
    static func delay(minutes: Int, after lastCheckedAt: Date?, now: Date = .now) -> TimeInterval {
        guard let lastCheckedAt else { return 0 }
        let due = lastCheckedAt.addingTimeInterval(TimeInterval(clamped(minutes) * 60))
        return max(due.timeIntervalSince(now), 0)
    }
}
