/// Notices when a running backup should be stopped: when nothing moves any more, when downloads from iCloud
/// are filling this Mac's disk, or when the backup disk is nearly full.
public struct BackupWatch: Sendable {
    /// Long, because restic reports nothing while macOS downloads one large file.
    static let stallLimit: Duration = .seconds(60 * 60)
    /// How many bytes must stay free on this Mac while files are being downloaded.
    public static let floor: Int64 = 2_000_000_000

    /// How the reason begins if nothing moves any more.
    static let stoodStill = "The backup stood still for "
    /// The reason if there is no space for more downloads.
    static let noSpaceForDownloads =
        "This Mac has less than 2 GB of free space. Backfetch needs more to download files from iCloud, so it "
        + "stopped the backup. \(Explanation.noHarm) Free up some space on this Mac, and the "
        + "next backup tries again."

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
        if isDownloading, freeSpace < Self.floor { return Self.noSpaceForDownloads }
        guard now - lastChange >= Self.stallLimit else { return nil }
        let files = lastProgress?.currentFiles ?? []
        return "\(Self.stoodStill)\(Self.stallLimit.components.seconds / 60) minutes"
            + (files.isEmpty ? "" : " while reading \(files.joined(separator: ", "))")
            + ", so Backfetch ended it. \(Explanation.noHarm) "
            + (files.isEmpty
                ? "Check that this Mac is online and that the backup location is connected."
                : "Check that this Mac is online and that you can open this in Finder.\n\nIf it always stops there, leave "
                    + "it out in Settings.")
    }
}
