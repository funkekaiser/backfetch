import Foundation

/// Decides whether the background job should back up when it starts, about once an hour.
public enum Schedule {
    /// How long after the start of the last backup the next one is due: an hour. After each failure in a row, whatever
    /// the reason, twice as long, up to 4 hours: 1, 2, 4, 4 and so on. Slightly less, so that waking a little early
    /// does not skip a turn.
    public static func wait(after status: Status) -> TimeInterval {
        let hours =
            switch status.failures ?? 0 {
            case ...1: 1.0
            case 2: 2.0
            default: 4.0
            }
        return hours * 60 * 60 - 5 * 60
    }

    /// Whether a backup is due. Incomplete backups count like complete ones.
    ///
    /// Also right after one that was waiting for its disk, because connecting the disk starts the job. Not after one
    /// that was stopped: whoever has stopped it does not want it back at once.
    public static func isDue(now: Date, status: Status?) -> Bool {
        guard let status else { return true }
        let last: Date?
        switch status.lastAttempt?.outcome {
        case .waitingForDisk: return true
        case .failed(let reason) where reason != Status.stoppedBackup:
            last = status.lastAttempt?.start
        case .failed, .complete, .incomplete, nil: last = status.lastSnapshot
        }
        guard let last else { return true }
        // A date in the future means that the clock was wrong. That must not stop backups.
        return now < last || now.timeIntervalSince(last) >= wait(after: status)
    }
}
