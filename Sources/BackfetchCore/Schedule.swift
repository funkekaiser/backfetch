import Foundation

/// Decides whether the background job should back up when it starts, about once an hour.
public enum Schedule {
    /// Slightly under an hour, so that waking a little early does not skip a turn.
    private static let interval: TimeInterval = 55 * 60

    /// Whether a backup is due. Incomplete backups count like complete ones.
    ///
    /// Also right after a backup that was waiting for its disk or has failed, because connecting the disk starts the
    /// job. Not after one that was stopped: whoever has stopped it does not want it back at once.
    public static func isDue(now: Date, status: Status?) -> Bool {
        guard let status, let lastSnapshot = status.lastSnapshot else { return true }
        switch status.lastAttempt?.outcome {
        case .waitingForDisk: return true
        case .failed(let reason) where reason != Status.stoppedBackup: return true
        case .failed, .complete, .incomplete, nil: break
        }
        // Without the sign, so that a date from a time when the clock was wrong does not stop backups.
        return abs(now.timeIntervalSince(lastSnapshot)) >= interval
    }
}
