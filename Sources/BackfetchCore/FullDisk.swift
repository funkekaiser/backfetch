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

        /// How many bytes of backups fit on a backup disk.
        public var room: Int64 { max(0, free - margin) }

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

    /// Which disk was full to the last byte, so that a clean-up could not even begin. Nil if restic did not say that
    /// there is no space, or if it is not known where.
    ///
    /// - Parameters:
    ///   - reason: restic's explanation.
    ///   - folder: the backup folder, or nil for a server.
    ///   - backupDisk: nil if that is not known, as for a server.
    ///   - mac: the volume with restic's temporary files, or nil if that is not known.
    public static func stoppingCleanUp(
        reason: String, folder: String?, backupDisk: Space?, mac: Space?
    ) -> FullDisk? {
        guard isMentioned(in: reason) else { return nil }
        // Usually it names the file that it could not write.
        // If the file is only gone, the disk can also have been pulled out.
        if let folder, reason.contains(folder + "/"),
            reason.contains(Self.noSpace) || backupDisk?.isBelowMargin == true
        {
            return .backupDisk
        }
        if let mac, mac.free < limit { return .mac }
        return backupDisk?.isBelowMargin == true ? .backupDisk : nil
    }

    /// Whether restic did nothing because there was no space for its lock. It looks for the locks of others before that.
    public static func hasStoppedLock(reason: String) -> Bool {
        reason.contains("unable to create lock in backend: ") && isMentioned(in: reason)
    }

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

    private static let noSpace = "no space left on device"

    /// On a full disk, restic can also complain that a file is gone which it was just writing there.
    static func isMentioned(in reason: String) -> Bool {
        reason.contains(noSpace)
            || reason.contains(/-tmp-\w+: no such file or directory/)
    }

    /// For the user.
    public var explanation: String {
        switch self {
        case .backupDisk:
            "The backup disk is full. Your stored backups are still there. Backfetch makes room if it can, and the next "
                + "backup tries again.\n\n2% of the disk, but no more than 20 GB, have to stay free. If this message "
                + "stays, move other files off this disk or use a larger one, but change nothing in the "
                + "backup folder."
        case .mac:
            "This Mac is running out of space, and a backup needs some for temporary files. \(Explanation.noHarm) Free up "
                + "some space on this Mac and try again."
        }
    }

    /// What the user can do about a full disk. Other files on it are often the only copy, so moving them comes first.
    public static let makeSpace =
        "Move other files off this disk, or delete those you no longer need and empty the Trash."

    /// The same for a disk with backups in it, in one sentence for the menu. Whoever deletes in a hurry must not begin there.
    public static let moveOtherFiles =
        "Move other files off this disk, but never delete anything in the backup folder yourself."

    /// What comes after ``moveOtherFiles``.
    public static let deleteOtherFiles =
        "You can also delete other files that you no longer need, and empty the Trash."

    /// For the user, if a clean-up could not begin because of that. On the backup disk, Backfetch cannot help itself.
    public var cleanUpExplanation: String {
        switch self {
        case .backupDisk:
            "The backup disk is completely full, so Backfetch cannot make room. Your stored backups are still there. "
                + "\(Self.moveOtherFiles)\n\n\(Self.deleteOtherFiles) Then back up again. If "
                + "there is nothing else on the disk, add a larger one in Settings."
        case .mac: explanation
        }
    }

    /// The same if it did begin, and some old backups may be gone already. It is not tried again with every backup,
    /// because the check before it can take hours.
    public var unfinishedCleanUpExplanation: String {
        switch self {
        case .backupDisk:
            "The backup disk is so full that Backfetch could not finish making room. Your newest backups are still "
                + "there. \(Self.moveOtherFiles)\n\n\(Self.deleteOtherFiles)"
        case .mac: explanation
        }
    }

    /// The same while there is damage. Then no old backup is removed.
    static let explanationWithDamage =
        "The backup disk is full, and because of the damage, Backfetch does not remove old backups to make room. "
        + "Change nothing in the backup folder yourself. \(makeSpace) If there is nothing else on it, add a larger disk in "
        + "Settings."

    /// The full disk that a text for the user is about, or nil if it is about something else.
    init?(explainedBy text: String) {
        let disk = [Self.backupDisk, .mac].first {
            [$0.explanation, $0.cleanUpExplanation, $0.unfinishedCleanUpExplanation].contains(text)
        }
        guard let disk else { return nil }
        self = disk
    }

    /// Whether a text for the user says that the backup disk is full, so that nobody reads it twice.
    public static func isAboutBackupDisk(_ text: String) -> Bool {
        Self(explainedBy: text) == .backupDisk
    }
}
