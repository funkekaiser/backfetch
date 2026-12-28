/// Which disk was full when restic failed. restic needs space at the destination, and also on this Mac
/// for temporary files, but its message does not reliably say which of the two ran out.
public enum FullDisk: Equatable, Sendable {
    /// The one with the backups.
    case backupDisk
    /// The one where restic puts temporary files.
    case mac

    /// The free space of a volume.
    public struct Space: Equatable, Sendable {
        /// Bytes that can still be written.
        public var free: Int64
        /// Bytes that fit on the volume when it is empty.
        public var size: Int64

        /// Creates a value.
        public init(free: Int64, size: Int64) {
            self.free = free
            self.size = size
        }

        /// What has to stay free on a backup disk, because restic needs space to clean up: 2%, but no more than
        /// 20 GB. In a test, it needed 0.1% of the repository.
        private var margin: Int64 { min(size / 50, 20_000_000_000) }

        /// Whether a backup to this disk has to be stopped.
        public var isBelowMargin: Bool { free < margin }

        /// How many bytes have to be free on a backup disk before the next try. Nobody knows how much that one
        /// needs, so it gets twice of what the stopped one had written. That doubles each time until it is
        /// enough. At least the margin once more, so that this is not needed every hour.
        public func goal(afterWriting written: Int64) -> Int64 {
            margin + max(2 * written, margin)
        }
    }

    /// Below this, this Mac counts as full. Not zero, because restic removes its unfinished files, up to
    /// a few hundred megabytes, before we can look.
    static let limit: Int64 = 500_000_000

    /// Nil if restic failed for another reason, or if it is not known which disk is full.
    ///
    /// Below its margin, the backup disk is full whatever restic says. Above it, only restic's own words count,
    /// so that no other reason is hidden.
    ///
    /// - Parameters:
    ///   - reason: restic's explanation, or ours if the margin of the backup disk was reached.
    ///   - backupDisk: nil if that is not known, as for a server.
    ///   - mac: the volume with restic's temporary files, or nil if that is not known.
    public init?(reason: String, backupDisk: Space?, mac: Space?) {
        // Once restic is stopped, it removes its unfinished files, and the disk can be just above the margin.
        if reason == Self.backupDisk.explanation || backupDisk?.isBelowMargin == true {
            self = .backupDisk
        } else if !Self.isMentioned(in: reason) {
            return nil
        } else if let mac, mac.free < Self.limit {
            self = .mac
        } else if backupDisk != nil {
            self = .backupDisk
        } else {
            return nil
        }
    }

    /// On a full disk, restic can also complain that a file is gone which it was just writing there.
    private static func isMentioned(in reason: String) -> Bool {
        reason.contains("no space left on device")
            || reason.contains(/-tmp-\w+: no such file or directory/)
    }

    /// For the user.
    public var explanation: String {
        switch self {
        case .backupDisk:
            "The backup disk is full. 2% of it, but no more than 20 GB, have to stay free. Backfetch removes "
                + "old backups if that helps, and tries again. You can also delete other files on the disk, but "
                + "nothing in the backup folder, or choose a larger disk in Settings."
        case .mac:
            "This Mac is running out of space, and a backup needs some for temporary files. Free up "
                + "some space on this Mac and try again."
        }
    }
}
