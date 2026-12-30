import BackfetchCore

/// The destination can be read but not changed.
public struct ReadOnlyDestination: Error, CustomStringConvertible {
    /// Whether it is only that this user account may not change the folder.
    var isForbidden = false

    /// For the user.
    public var description: String {
        isForbidden
            ? "Your user account may not change the backup folder, so no new backup was made. The stored ones are still "
                + "there. Click the folder in Finder, choose Get Info, and allow “Read & Write” under Sharing & "
                + "Permissions."
            : "macOS can only read the backup disk and not write to it, so no new backup was made. The stored ones are "
                + "still there. If the disk has a switch against writing, turn that off, or else check the disk with "
                + "First Aid in Disk Utility."
    }
}

/// restic was not started, for a reason that is meant for the user as it is.
struct NotStarted: DetailedError {
    var description: String
    var details: String?
}

/// The user has turned Backfetch off.
public struct TurnedOff: Error, CustomStringConvertible {
    /// For the user.
    public var description: String {
        "Backfetch is turned off, so nothing is being backed up. Open Backfetch to turn it on again."
    }
}

/// There is no configuration yet.
public struct NotSetUp: Error, CustomStringConvertible {
    /// Creates the error.
    public init() {}

    /// For the user.
    public var description: String {
        "Backfetch is not set up on this Mac yet, so nothing is being backed up. Open Backfetch to set it up."
    }
}
