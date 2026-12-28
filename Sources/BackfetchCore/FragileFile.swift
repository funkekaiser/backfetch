/// Files of which a copy is probably useless if they change while they are being read: disk images,
/// encrypted containers and the disks of virtual machines. For these, Backfetch checks that they did
/// not change meanwhile.
///
/// Not for all files, because logs and the databases of apps change all the time, and nearly every
/// backup would be incomplete.
public enum FragileFile {
    /// Smaller ones are read in an instant.
    static let minimumSize: Int64 = 10_000_000
    /// The README lists them.
    static let extensions = [
        "dmg", "sparseimage", "img", "hc", "tc",
        "vmdk", "vdi", "vhd", "vhdx", "qcow2", "hdd", "hds", "raw",
    ]

    /// Whether a file is one of them, by its name and size.
    public static func isFragile(path: String, size: Int64) -> Bool {
        guard size >= minimumSize, let dot = path.utf8.lastIndex(of: UInt8(ascii: ".")) else {
            return false
        }
        return extensions.contains(path[path.index(after: dot)...].lowercased())
    }

    /// Whether a file changed while restic read it.
    ///
    /// - Parameters:
    ///   - saved: the file in the new snapshot. restic takes note of the times before it reads.
    ///   - now: the file after restic has finished it.
    ///   - wasInICloud: whether restic may have downloaded it, which changes the ctime and rounds the
    ///     time.
    public static func hasChanged(
        since saved: SnapshotFile, now: FileState, wasInICloud: Bool
    ) -> Bool {
        guard now.isRegularFile, now.size == saved.size, now.inode == saved.inode else {
            return true
        }
        return wasInICloud
            ? !now.modified.isAboutTheSame(as: saved.modified)
            : now.modified != saved.modified || now.changed != saved.changed
    }

    /// For a file that changed while it was read.
    public static func inUse(_ path: String) -> MissedItem {
        MissedItem(
            path: path,
            reason:
                "It was in use and changed while it was being read, so its copy may be unusable. "
                + "Close it before the next backup.",
            hasDoubtfulCopy: true)
    }

    /// For a file that could not be compared.
    public static func unknown(_ path: String) -> MissedItem {
        MissedItem(
            path: path,
            reason:
                "Backfetch could not check whether it changed while it was being read. If it did, "
                + "its copy may be unusable, and the next backup reads it again.",
            hasDoubtfulCopy: true)
    }
}
