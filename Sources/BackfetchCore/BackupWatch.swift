/// Notices when a running backup should be stopped: when nothing moves any more, when downloads from iCloud
/// are filling this Mac's disk, or when the backup disk is nearly full.
public struct BackupWatch: Sendable {
    /// Long, because restic reports nothing while macOS downloads one large file.
    static let stallLimit: Duration = .seconds(60 * 60)
    /// How many bytes must stay free on this Mac while files are being downloaded.
    public static let floor: Int64 = 2_000_000_000

    private let isDownloading: Bool
    private var lastChange: Duration
    private var lastProgress: BackupMessage.Progress?

    /// Creates a watch.
    ///
    /// - Parameters:
    ///   - now: the time on any clock that stands still while the Mac sleeps.
    ///   - isDownloading: whether the backup may download anything from iCloud.
    public init(now: Duration, isDownloading: Bool) {
        lastChange = now
        self.isDownloading = isDownloading
    }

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
    ///
    /// - Parameters:
    ///   - freeSpace: on this Mac.
    ///   - backupDisk: nil if that cannot be measured, which is no reason to stop.
    public func reasonToStop(
        now: Duration, freeSpace: Int64, backupDisk: FullDisk.Space? = nil
    ) -> String? {
        if let backupDisk, backupDisk.isBelowMargin { return FullDisk.backupDisk.explanation }
        if isDownloading, freeSpace < Self.floor {
            return "This Mac is running out of space, because files from iCloud have to be "
                + "downloaded for the backup. Free up some space and try again."
        }
        guard now - lastChange >= Self.stallLimit else { return nil }
        let files = lastProgress?.currentFiles ?? []
        return "Nothing moved for \(Self.stallLimit.components.seconds / 60) minutes"
            + (files.isEmpty ? "." : " while reading \(files.joined(separator: ", ")).")
    }
}
