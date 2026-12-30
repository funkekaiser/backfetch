import Foundation

/// Files of which a copy is probably useless if they change while they are being read: disk images,
/// encrypted containers and the disks of virtual machines. For these, Backfetch looks at their date
/// right after they were read.
///
/// Not for all files, because logs and the databases of apps change all the time, and nearly every
/// backup would be incomplete.
public enum FragileFile {
    /// Smaller ones are read in an instant.
    static let minimumSize: Int64 = 10_000_000
    /// `docs/limits.md` lists them.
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

    /// Whether a file has changed since the backup began. If that was before restic opened it, its copy is fine,
    /// and it is only read once more.
    ///
    /// - Parameters:
    ///   - file: its state right after restic has read it.
    ///   - wasInICloud: whether restic may have downloaded it, which changes the ctime. Otherwise the ctime
    ///     counts, because encrypted containers can set the other time back.
    public static func isInUse(_ file: FileState, start: Date, wasInICloud: Bool) -> Bool {
        (wasInICloud ? file.modified : file.changed).date >= start
    }

    /// For a file that was in use.
    public static func inUse(_ path: String) -> MissedItem {
        MissedItem(
            path: path,
            reason:
                "It was in use during the backup, so its copy may be unusable. "
                + "Close it before the next backup.", isOurs: true)
    }
}
