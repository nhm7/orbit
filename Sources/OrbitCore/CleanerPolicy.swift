import Foundation

public enum CleanerPolicy {
    /// Returns true only when `lastUsed` is strictly older than `minUnusedDays`.
    public static func isEligibleForCleanup(
        lastUsed: Date,
        minUnusedDays: Int,
        now: Date = Date()
    ) -> Bool {
        let days = max(1, minUnusedDays)
        let cutoff = now.addingTimeInterval(-(Double(days) * 86_400.0))
        return lastUsed < cutoff
    }
}
