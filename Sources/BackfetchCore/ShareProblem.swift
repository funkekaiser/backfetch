/// Why a shared folder cannot be used.
public enum ShareProblem: DetailedError, Equatable {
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
    /// macOS lists another shared folder in our place.
    case otherShare
    /// macOS does not let us use files on servers.
    case blockedByMacOS
    /// The first look into the folder was not answered, maybe because macOS is asking the user.
    case noFirstAnswer
    /// The server does not let this user write, or not even look.
    case noPermission
    /// There is no more space on the server, or not for this user.
    case full
    /// The backup folder is not there.
    case folderMissing
    /// No sign of life for a long time while restic was working.
    case stoppedAnswering
    /// The connection is gone.
    case interrupted
    /// Anything else, in the words of macOS.
    case unknown(String)

    /// What a code of macOS means when it connects a shared folder.
    ///
    /// 60 is "timed out", but comes within about a second for an unknown name. From a server that is silent, it was seen
    /// after 60 to 87 seconds.
    ///
    /// - Parameter seconds: how long macOS took to say so.
    public init(code: Int32, share: String, after seconds: Double) {
        self =
            switch code {
            case 80: .loginRefused
            case 60: seconds < 20 ? .noSuchShare(share) : .silent
            case 61: .notOffered
            case 65: .notFound
            default: .unknown("macOS could not connect the shared folder (code \(code)).")
            }
    }

    /// What it means if one of the small programs of macOS, such as `ls`, cannot use the backup folder.
    public init(toolErrors: String) {
        func says(_ words: String...) -> Bool { words.contains { toolErrors.contains($0) } }
        self =
            if says("Operation not permitted") {
                .blockedByMacOS
            } else if says("Permission denied", "Read-only file system") {
                .noPermission
            } else if says("No space left on device", "Disc quota exceeded") {
                .full
            } else if says("No such file or directory") {
                .folderMissing
            } else if says(
                "Input/output error", "Device not configured", "Socket is not connected",
                "Operation timed out", "Broken pipe", "Connection reset by peer")
            {
                .interrupted
            } else {
                .unknown(toolErrors.isEmpty ? "There was no message." : toolErrors)
            }
    }

    /// For the user.
    public var description: String {
        let safety =
            switch self {
            case .folderMissing, .unknown: Explanation.mayBeHarmed
            default: Explanation.noHarm
            }
        return "\(whatHappened) \(safety) \(whatToDo)"
    }

    /// The same for setup, when there are no older backups yet.
    public var textInSetup: String { "\(whatHappened) \(whatToDo)" }

    /// What macOS said.
    public var details: String? { if case .unknown(let words) = self { words } else { nil } }

    private var whatHappened: String {
        switch self {
        case .loginRefused: "The server did not accept the user name or password."
        case .noSuchShare(let name):
            "There is no shared folder “\(name)” on this server, or this user may not open it."
        case .silent: "The server does not answer. It may be asleep or switched off."
        case .notOffered: "This computer was found, but it does not offer shared folders."
        case .notFound: "The server was not found."
        case .otherShare:
            "macOS connected another shared folder than the one that was asked for."
        case .blockedByMacOS: "macOS does not allow Backfetch to use network volumes."
        case .noFirstAnswer: "macOS or the server did not answer."
        case .noPermission: "The server does not let this user save files in the shared folder."
        case .full: "The server is full."
        case .folderMissing: "The backup folder is no longer in its place."
        case .stoppedAnswering: "The server stopped answering during the backup."
        case .interrupted: "The connection to the server was interrupted."
        case .unknown:
            "Backfetch could not use the shared folder, and does not know why."
        }
    }

    private var whatToDo: String {
        switch self {
        case .loginRefused: "Enter them again."
        case .noSuchShare: "Check the name, and on the server what this user may open."
        case .silent: "Check that it is switched on, and try again."
        case .notOffered: "Turn on file sharing (SMB) there."
        case .notFound:
            "Check that this Mac is in the same network, and that Backfetch is allowed in System Settings > "
                + "Privacy & Security > Local Network."
        case .otherShare: "Check the names of the server and of the shared folder."
        case .blockedByMacOS:
            "Allow it in System Settings > Privacy & Security > Files and Folders."
        case .noFirstAnswer:
            "If macOS shows a question, answer it, even if it is about another app. If it is about Backfetch, click "
                + "Allow. Then try again."
        case .noPermission: "Allow writing on the server."
        case .full: "Make room there, but change nothing in the backup folder."
        case .folderMissing:
            "If it was moved or renamed, put it back. If it was deleted, add a new backup location in Settings."
        case .stoppedAnswering, .interrupted: "The next backup connects again by itself."
        case .unknown:
            "Try to connect it in Finder, with Go > Connect to Server. If that does not help, ask for help and include "
                + "the details."
        }
    }
}
