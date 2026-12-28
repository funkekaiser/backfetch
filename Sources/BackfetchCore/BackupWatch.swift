/// Notices when a running backup should be stopped: when nothing moves any more, or when downloads
/// from iCloud are filling this Mac's disk.
public struct BackupWatch: Sendable {
    /// Long, because restic reports nothing while macOS downloads one large file.
    static let stallLimit: Duration = .seconds(60 * 60)
    static let normalFloor: Int64 = 5_000_000_000

    private let floor: Int64?
    private var lastChange: Duration
    private var lastProgress: BackupMessage.Progress?

    /// Creates a watch.
    ///
    /// - Parameters:
    ///   - now: the time on any clock that stands still while the Mac sleeps.
    ///   - floor: from ``floor(freeSpace:)``, or nil if the backup will not download anything.
    public init(now: Duration, floor: Int64?) {
        lastChange = now
        self.floor = floor
    }

    /// How many bytes must stay free on this Mac. Keep the value until there is a snapshot. Worked out
    /// again after each failed try, it would halve every time until the disk is full.
    ///
    /// Many Macs that keep files in iCloud are nearly full. Those get a lower floor, because
    /// otherwise they could never be backed up.
    public static func floor(freeSpace: Int64) -> Int64 { min(normalFloor, freeSpace / 2) }

    /// Takes note of a message from restic.
    public mutating func record(_ message: BackupMessage, now: Duration) {
        if case .progress(let progress) = message {
            // restic repeats this line even if nothing happens.
            if progress == lastProgress { return }
            lastProgress = progress
        }
        lastChange = now
    }

    /// Why the backup should be stopped, or nil if all is well.
    public func reasonToStop(now: Duration, freeSpace: Int64) -> String? {
        if let floor, freeSpace < floor {
            return "This Mac is running out of space, because files from iCloud have to be "
                + "downloaded for the backup. Free up some space and try again."
        }
        guard now - lastChange >= Self.stallLimit else { return nil }
        let files = lastProgress?.currentFiles ?? []
        return "Nothing moved for \(Self.stallLimit.components.seconds / 60) minutes"
            + (files.isEmpty ? "." : " while reading \(files.joined(separator: ", ")).")
    }
}
