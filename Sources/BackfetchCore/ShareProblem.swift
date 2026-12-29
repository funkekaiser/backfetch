/// Why a shared folder cannot be used.
public enum ShareProblem: Error, Equatable, Sendable, CustomStringConvertible {
    /// Wrong user name or password.
    case loginRefused
    /// There is no shared folder with this name, or not for this user.
    case noSuchShare(String)
    /// The server did not answer in time.
    case silent
    /// The computer is there, but nothing listens.
    case notOffered
    /// There is no way to the server.
    case notFound
    /// Any other code of macOS.
    case other(Int32)
    /// macOS lists another shared folder in our place.
    case otherShare
    /// macOS does not let us use files on servers.
    case blockedByMacOS
    /// The first look into the folder was not answered, maybe because macOS is asking the user.
    case noFirstAnswer
    /// The server does not let this user write, or not even look.
    case noPermission
    /// The backup folder is not there.
    case folderMissing
    /// No sign of life for a long time while restic was working.
    case stoppedAnswering
    /// The connection is gone.
    case interrupted

    /// What a code of macOS means when it connects a shared folder.
    ///
    /// 60 is "timed out", but came within a second for an unknown name, and only after 87 seconds from a server that
    /// is silent. We do not wait that long, see ``silent``.
    public init(code: Int32, share: String) {
        self =
            switch code {
            case 80: .loginRefused
            case 60: .noSuchShare(share)
            case 61: .notOffered
            case 65: .notFound
            default: .other(code)
            }
    }

    /// What it means if one of the small programs of macOS, such as `ls`, cannot use the backup folder.
    public init(toolErrors: String) {
        self =
            if toolErrors.contains("Operation not permitted") {
                .blockedByMacOS
            } else if toolErrors.contains("Permission denied")
                || toolErrors.contains("Read-only file system")
            {
                .noPermission
            } else if toolErrors.contains("No such file or directory") {
                .folderMissing
            } else {
                .interrupted
            }
    }

    /// Whether to wait quietly, as for a disk that is not connected: the server is just not there.
    public var canWait: Bool {
        switch self {
        case .silent, .notOffered, .notFound: true
        default: false
        }
    }

    /// For the user.
    public var description: String { textInSetup + " Your older backups were not changed." }

    /// The same for setup, when there are no older backups yet.
    public var textInSetup: String {
        switch self {
        case .loginRefused:
            "The server did not accept the user name or password. Enter them again."
        case .noSuchShare(let name):
            "There is no shared folder “\(name)” on this server, or this user may not open it. Check the name."
        case .silent: "The server does not answer. It may be asleep or switched off."
        case .notOffered:
            "This computer was found, but it does not offer shared folders. Turn on file sharing (SMB) there."
        case .notFound:
            "The server was not found. Is this Mac in the same network? Also check that Backfetch is allowed in "
                + "System Settings > Privacy & Security > Local Network."
        case .other(let code):
            "macOS could not connect the shared folder (code \(code)). Try to connect it in Finder, with Go > "
                + "Connect to Server."
        case .otherShare:
            "macOS connected another shared folder than the one that was asked for. Check the names of the server and "
                + "of the shared folder."
        case .blockedByMacOS:
            "macOS does not allow Backfetch to use network volumes. Allow it in System Settings > Privacy & "
                + "Security > Files and Folders."
        case .noFirstAnswer:
            "macOS or the server did not answer. If macOS shows a question about Backfetch, click Allow and try again."
        case .noPermission:
            "This user may not save files in the shared folder. Allow writing on the server."
        case .folderMissing:
            "The backup folder is no longer in its place. If it was moved or renamed, put it back."
        case .stoppedAnswering:
            "The server stopped answering during the backup. The next backup connects again by itself."
        case .interrupted:
            "The connection to the server was interrupted. The next backup connects again by itself."
        }
    }
}
