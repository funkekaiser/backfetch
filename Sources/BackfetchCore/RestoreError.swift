import Foundation

/// Why a restore did not start or restored nothing, or was ended by us.
public enum RestoreError: Error, Equatable, CustomStringConvertible {
    /// The list of paths was empty.
    case nothingRequested
    /// Not an absolute path, or it contains `.` or `..`.
    case invalidPath(String)
    /// There is already something with the name of the new folder.
    case folderExists(String)
    /// A check or `prune` locks the repository for all others.
    case beingChecked
    /// There is no space for restic's lock on the repository. Then a backup must not run meanwhile.
    case backupRunning
    /// The files do not fit there, by at least so many bytes. Ended before the disk was full. What was restored until then
    /// is in this folder, or nil if that is nothing.
    case notEnoughSpace(missing: Int64, isOnThisMac: Bool, folder: URL?)
    /// The snapshot contains none of these.
    case notInSnapshot([String])

    /// For the user.
    public var description: String {
        switch self {
        case .nothingRequested:
            "Choose at least one file or folder to restore."
        case .invalidPath(let path):
            "\(path) is not a full path. It has to start with / and must not contain . or .. parts."
        case .folderExists(let path):
            "\(path) already exists. Choose a new folder, so that nothing is overwritten."
        case .beingChecked:
            "Backfetch is checking or tidying up your backups right now. Wait until that is done, or stop it "
                + "in the menu."
        case .backupRunning:
            "The backup disk or this Mac is completely full. Then files can only be restored while no backup to this "
                + "location runs or waits. Nothing was restored, and your backups were not changed. Stop the backup in "
                + "the menu, then try again."
        case .notEnoughSpace(let missing, let isOnThisMac, let folder):
            // In English, like the rest.
            "There is not enough space for this restore. The disk needs at least "
                + missing.formatted(
                    .byteCount(style: .file).locale(Locale(identifier: "en_US")))
                + " more" + (isOnThisMac ? ", because 2 GB have to stay free on this Mac" : "")
                + ". "
                + (folder.map {
                    "What was restored until then is in “\($0.path)”. The last files in it may be cut off, so better delete "
                        + "it. "
                } ?? "Nothing was restored. ")
                + "Your backups were not changed. Free up some space, choose another disk, or restore fewer files at once."
        case .notInSnapshot(let paths):
            "Not in this backup: \(paths.joined(separator: ", ")). Nothing was restored. Another backup may have it."
        }
    }
}
