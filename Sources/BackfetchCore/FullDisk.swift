/// Which disk was full when restic failed. restic needs space at the destination, and also on this Mac
/// for temporary files, but its message does not reliably say which of the two ran out.
public enum FullDisk: Equatable, Sendable {
    /// The one with the backups.
    case backupDisk
    /// The one where restic puts temporary files.
    case mac
    /// Both are nearly full, so either could be the reason.
    case both

    /// The free space of a volume.
    public struct Space: Equatable, Sendable {
        /// The same number for every folder on the volume, as long as it is mounted.
        public var volume: Int32
        /// Bytes that can still be written.
        public var free: Int64

        /// Creates a value.
        public init(volume: Int32, free: Int64) {
            self.volume = volume
            self.free = free
        }
    }

    /// Below this, a disk counts as full. Not zero, because restic removes its unfinished files, up to
    /// a few hundred megabytes, before we can look.
    static let limit: Int64 = 500_000_000

    /// Nil if restic failed for another reason, or if neither disk is known to be full.
    ///
    /// - Parameters:
    ///   - reason: restic's explanation.
    ///   - backupDisk: nil if that is not known, as for a server.
    ///   - mac: the volume with restic's temporary files, or nil if that is not known.
    public init?(reason: String, backupDisk: Space?, mac: Space?) {
        guard Self.isMentioned(in: reason) else { return nil }
        let isBackupDiskFull = backupDisk.map { $0.free < Self.limit } ?? false
        let isMacFull = mac.map { $0.free < Self.limit } ?? false
        switch (isBackupDiskFull, isMacFull) {
        case (true, true): self = backupDisk?.volume == mac?.volume ? .backupDisk : .both
        case (true, false): self = .backupDisk
        case (false, true): self = .mac
        case (false, false): return nil
        }
    }

    /// Whether restic says that some disk is full.
    public static func isMentioned(in reason: String) -> Bool {
        reason.contains("no space left on device")
    }

    /// Whether removing old data from the repository can help.
    public var includesBackupDisk: Bool { self != .mac }

    /// For the user.
    public var explanation: String {
        switch self {
        case .backupDisk:
            "The backup disk is full, so nothing new can be backed up. Delete other files on "
                + "the disk, but nothing in the backup folder, or choose a larger disk in Settings."
        case .mac:
            "This Mac is running out of space, and a backup needs some for temporary files. Free up "
                + "some space on this Mac and try again."
        case .both:
            "The backup disk and this Mac are both nearly full, so nothing new can be backed up. "
                + "Free up space on both, but delete nothing in the backup folder."
        }
    }
}
