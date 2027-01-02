/// A cause that restic, ssh or a storage provider names so clearly that it is not a guess.
public enum KnownCause: Equatable, Sendable, CaseIterable {
    /// The address is not found, or nobody answers there.
    case noConnection
    /// The connection to a server ended before anything was read or saved. ssh knows why, but restic often ends before
    /// it has passed that on.
    case noSession
    /// The server does not know our SSH key.
    case sshKeyRefused
    /// The server has another key than the one that the user has confirmed.
    case otherServerKey
    /// An SFTP server does not let this user into the folder, or not change something in it.
    case folderRefused
    /// An SFTP server did not make the folder for a new repository, and gave no reason. OpenSSH also says it like that if
    /// the folder around it is missing and cannot be made.
    case folderNotMade
    /// The storage provider does not accept the access keys.
    case loginRefused
    /// A disk is full, or there is no more space at the location. Nobody knows which.
    case noSpace

    /// A part of the stored backups is not what was saved. It can also have come to harm on its way here.
    case damagedData

    /// A file with stored data is not there. It is gone, or the whole location is.
    case missingData

    /// Nil if the words could mean something else too.
    public init?(in reason: String) {
        func says(_ words: String...) -> Bool { words.contains { reason.contains($0) } }
        if FullDisk.isMentioned(in: reason) {
            self = .noSpace
        } else if says(
            " is damaged: ", "invalid data returned", "ciphertext verification failed")
        {
            self = .damagedData
        } else if reason.contains(#/\/data\/[0-9a-f]{2}\/[0-9a-f]{64}: no such file or directory/#)
        {
            self = .missingData
        } else if says("Host key verification failed") {
            self = .otherServerKey
        } else if says("Permission denied (") {
            // ssh lists there what the server would have accepted. A file that cannot be opened has no brackets.
            self = .sshKeyRefused
        } else if reason.contains(#/(^|: )(MkdirAll|OpenFile|Open|Lstat) .+: permission denied/#) {
            // Only restic's code for SFTP writes these words with capitals. On a disk it is "open …: permission denied".
            self = .folderRefused
        } else if reason.contains(
            #/create repository at .+: MkdirAll .+: (sftp: "Failure"|mkdir .+: not a directory)/#)
        {
            self = .folderNotMade
        } else if says(
            "The Access Key Id you provided does not exist",
            "The request signature we calculated does not match", "Access Denied")
        {
            self = .loginRefused
        } else if says("dial tcp", "no such host", "Could not resolve hostname")
            || reason.contains(#/ssh: connect to host .+ port \d+: /#)
        {
            self = .noConnection
        } else if says("unable to start the sftp session") {
            self = .noSession
        } else {
            return nil
        }
    }

    /// For the user.
    public var words: String {
        switch self {
        case .noConnection:
            "Backfetch cannot reach this backup location. \(Explanation.noHarm) Check that this Mac "
                + "is online, that the server is switched on and that its address is still right, then try again."
        case .noSession:
            "Backfetch could not connect to the server. \(Explanation.noHarm) Check that this Mac is online, that the "
                + "server is switched on, and that it still accepts the SSH key of Backfetch, then try again."
        case .sshKeyRefused:
            "The server does not accept the SSH key of Backfetch. \(Explanation.noHarm) Check the "
                + "user name, and that the line with the key of Backfetch is in the file “authorized_keys” on the "
                + "server or on the page of your provider.\n\n"
                + "To copy that line for a location that is set up already, click it in Settings, then “Edit Login…” and "
                + "“Copy SSH Key”."
        case .otherServerKey:
            "The server shows another key than before, so Backfetch did not connect. \(Explanation.noHarm) "
                + "Ask whoever runs the server: it was set up anew, or somebody else is in its place.\n\n"
                + "If they confirm the new key, click this location in Settings, then “Edit Login…”. There you can accept it."
        case .folderRefused:
            "The server does not give Backfetch access to the backup folder, or to something in it. "
                + "\(Explanation.noHarm) Check on the server that the user of Backfetch may read and write there, then "
                + "try again.\n\nIf the folder is new, also check that its path is right. \(Self.serverPaths)"
        case .folderNotMade:
            "The server did not make the folder for the backups, and does not say why. \(Explanation.noHarm) Check that "
                + "its path is right, that the folder around it is there already, and that the server has free space.\n\n\(Self.serverPaths)"
        case .loginRefused:
            "The storage provider does not accept the access keys. \(Explanation.noHarm) Enter both keys "
                + "again: if this location is set up already, click it in Settings, then “Edit Login…”.\n\nIf that does not help, they may not be allowed to use this "
                + "bucket. Check that at your provider."
        case .noSpace:
            "There is not enough space, at this backup location or on this Mac. \(Explanation.noHarm) "
                + "Free up some space on this Mac, or get more at the location, but change nothing in the backup "
                + "folder yourself."
        case .missingData:
            "Backfetch could not find a part of your stored backups. If the disk was disconnected, connect it and try again. "
                + "Otherwise the backups are damaged: try an older one, or one in another location."
        case .damagedData:
            "Backfetch could not read a part of your stored backups, which may be damaged. The files on this Mac are not "
                + "affected. If this is your only backup location, add another one in Settings."
        }
    }

    private static let serverPaths =
        "Over SFTP, some servers show other paths than elsewhere: on a Synology, leave out “/volume1”."
}

extension Explanation {
    /// Why restic did not do what it was told to.
    ///
    /// - Parameter reason: see ``ResticFailure/reason(in:)``.
    public init(restic reason: String?, exitCode: Int32) {
        let details = reason ?? "restic stopped with exit code \(exitCode)"
        self.init(
            KnownCause(in: details)?.words
                ?? "Something went wrong while Backfetch worked with this backup location, and it does not know why. "
                + "\(Explanation.mayBeHarmed) Check that the location is connected and has free space, and try again.\n\n"
                + "If that does not help, ask for help and include the details.",
            details: details)
    }
}
