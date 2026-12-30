import Foundation

/// Decides whether the background job should back up when it starts, about once an hour.
public enum Schedule {
    /// An hour, or slightly less, so that waking a little early does not skip a turn.
    private static let hour: TimeInterval = 55 * 60

    /// How long after the last backup the next one is due: an hour. After each failure in a row, whatever the reason,
    /// twice as long, up to 4 hours: 1, 2, 4, 4 and so on. Slightly less, as for one hour.
    public static func wait(after status: Status) -> TimeInterval {
        let hours =
            switch status.failures ?? 0 {
            case ...1: 1.0
            case 2: 2.0
            default: 4.0
            }
        return (hours - 1) * 60 * 60 + hour
    }

    /// Whether a backup is due. Incomplete backups count like complete ones.
    ///
    /// The time counts from the end of the last one, so that all others that waited for that get their turn first. But
    /// from when it asked for its turn if it was over within the hour, or a backup of ten minutes would skip every
    /// other hour.
    ///
    /// Also right after one that was waiting for its disk, because connecting the disk starts the job, and
    /// after one that was waiting for Wi-Fi. Not after one that was stopped: whoever has stopped it does not want it back at once.
    public static func isDue(now: Date, status: Status?) -> Bool {
        guard let status else { return true }
        let last: Date?
        switch status.lastAttempt?.outcome {
        case .waitingForDisk, .waitingForWiFi: return true
        case .stopped, nil: last = status.lastSnapshot
        case .complete, .incomplete, .failed:
            last = status.lastAttempt.map { attempt in
                let asked = attempt.asked ?? attempt.start
                return attempt.end.timeIntervalSince(asked) < hour ? asked : attempt.end
            }
        }
        guard let last else { return true }
        // A date in the future means that the clock was wrong. That must not stop backups.
        return now < last || now.timeIntervalSince(last) >= wait(after: status)
    }
}
