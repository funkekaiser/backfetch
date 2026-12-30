/// Why a restore did not start or restored nothing.
public enum RestoreError: Error, Equatable, CustomStringConvertible {
    /// The list of paths was empty.
    case nothingRequested
    /// Not an absolute path, or it contains `.` or `..`.
    case invalidPath(String)
    /// There is already something with the name of the new folder.
    case folderExists(String)
    /// A check or `prune` locks the repository for all others.
    case beingChecked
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
        case .notInSnapshot(let paths):
            "Not in this backup: \(paths.joined(separator: ", ")). Nothing was restored. Another backup may have it."
        }
    }
}
