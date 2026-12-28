import Foundation

/// Decides whether the background job should back up when it starts, about once an hour.
public enum Schedule {
    /// Slightly under an hour, so that waking a little early does not skip a turn.
    private static let interval: TimeInterval = 55 * 60

    /// Whether a backup is due. Incomplete backups count like complete ones.
    ///
    /// - Parameter lastSnapshot: when the last backup that made a snapshot started, or nil if none did.
    public static func isDue(now: Date, lastSnapshot: Date?) -> Bool {
        // Without the sign, so that a date from a time when the clock was wrong does not stop backups.
        lastSnapshot.map { abs(now.timeIntervalSince($0)) >= interval } ?? true
    }
}
