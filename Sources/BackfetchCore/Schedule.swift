import Foundation

/// Decides whether the background job should back up when it starts, about once an hour.
public struct Schedule: Sendable {
    /// Slightly under an hour, so that waking a little early does not skip a turn.
    private static let normalInterval: TimeInterval = 55 * 60
    private static let batteryInterval: TimeInterval = 24 * 60 * 60

    /// Whether a backup is due.
    ///
    /// Incomplete backups count like complete ones. Otherwise one file that can never be read would
    /// make a Mac on battery back up every hour.
    ///
    /// - Parameters:
    ///   - lastSnapshot: when the last backup that made a snapshot started, or nil if none did.
    ///   - onBattery: on battery, one backup a day is enough.
    public static func isDue(now: Date, lastSnapshot: Date?, onBattery: Bool) -> Bool {
        guard let lastSnapshot else { return true }
        let age = now.timeIntervalSince(lastSnapshot)
        // A date in the future means that the clock was wrong at some point.
        return age < 0 || age >= (onBattery ? batteryInterval : normalInterval)
    }
}
