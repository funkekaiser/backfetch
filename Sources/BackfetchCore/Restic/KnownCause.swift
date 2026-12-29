/// A cause that restic, ssh or a storage provider names so clearly that it is not a guess.
public enum KnownCause: Equatable, Sendable, CaseIterable {
    /// The address is not found, or nobody answers there.
    case noConnection
    /// The server does not know our SSH key.
    case sshKeyRefused
    /// The server has another key than the one that the user has confirmed.
    case otherServerKey
    /// The storage provider does not accept the access keys.
    case loginRefused
    /// A disk is full, or there is no more space at the location. Nobody knows which.
    case noSpace

    /// Nil if the words could mean something else too.
    public init?(in reason: String) {
        func says(_ words: String...) -> Bool { words.contains { reason.contains($0) } }
        if FullDisk.isMentioned(in: reason) {
            self = .noSpace
        } else if says("Host key verification failed") {
            self = .otherServerKey
        } else if says("Permission denied (") {
            // ssh lists there what the server would have accepted. A file that cannot be opened has no brackets.
            self = .sshKeyRefused
        } else if says(
            "The Access Key Id you provided does not exist",
            "The request signature we calculated does not match", "Access Denied")
        {
            self = .loginRefused
        } else if says("dial tcp", "no such host", "Could not resolve hostname")
            || reason.contains(#/ssh: connect to host .+ port \d+: /#)
        {
            self = .noConnection
        } else {
            return nil
        }
    }

    /// For the user.
    public var words: String {
        switch self {
        case .noConnection:
            "Backfetch cannot reach this backup location. This does not harm the backups you have. Check that this Mac "
                + "is online, that the server is switched on, and that the address is still right. Then try again."
        case .sshKeyRefused:
            "The server does not accept the SSH key of Backfetch. This does not harm the backups you have. Check the "
                + "user name, and that the line with the key of Backfetch is in the file “authorized_keys” on the "
                + "server or on the page of your provider. Then try again."
        case .otherServerKey:
            "The server shows another key than before, so Backfetch did not connect. This does not harm the backups "
                + "you have. It happens when a server was set up anew, but it could also be somebody else in its "
                + "place. Ask whoever runs the server before you go on."
        case .loginRefused:
            "The storage provider does not accept the access keys. This does not harm the backups you have. Check that "
                + "both keys are right and may use this bucket. If they have changed, click this location in Settings "
                + "and enter them again."
        case .noSpace:
            "There is not enough space, at this backup location or on this Mac. This does not harm the backups you "
                + "have. Free up some space on this Mac, or get more at the location. Change nothing in the backup "
                + "folder yourself."
        }
    }
}

extension Explanation {
    /// Why restic did not do what it was told to.
    ///
    /// - Parameter reason: see ``ResticFailure/reason(in:)``.
    public init(restic reason: String?, exitCode: Int32) {
        let details = reason ?? "restic stopped with exit code \(exitCode)"
        self.init(
            KnownCause(in: details)?.words
                ?? "Something went wrong while Backfetch worked with this backup location, and it does not know why. This does not harm "
                + "the backups you have. Check that the location is connected and has free space, and try again. If "
                + "that does not help, ask for help and include the details.",
            details: details)
    }
}
