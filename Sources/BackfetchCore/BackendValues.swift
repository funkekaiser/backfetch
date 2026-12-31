import Foundation

/// The keys of both sides of an SSH connection.
public struct SSHKeys: Equatable, Sendable {
    /// The public key of Backfetch, one line for the file `authorized_keys` on the server.
    public var ours: String
    /// What the server has shown. Not to be trusted before the user has compared the fingerprint.
    public var server: SSHHostKey

    /// Creates a value.
    public init(ours: String, server: SSHHostKey) {
        self.ours = ours
        self.server = server
    }
}

/// Where the user wants the backups to go, with what is needed to get there for the first time.
public enum NewDestination: Equatable, Sendable {
    /// A folder on a disk, as picked by the user.
    case folder(URL)
    /// A server, with the host key that the user has confirmed.
    case sftp(Destination.SFTP)
    /// S3-compatible storage.
    case s3(Destination.S3, S3Keys)
}

/// How to reach the backups of a destination in the list, after something has changed at the server or the provider. Of
/// the same kind as the destination.
public enum NewLogin: Equatable, Sendable {
    /// The server, with the host key that the user has confirmed, or the one from before.
    case sftp(Destination.SFTP)
    /// The access keys. The bucket stays the same.
    case s3(S3Keys)
}

/// The access keys for S3 storage.
///
/// Deliberately not `Codable`, and it prints as a placeholder, to keep them out of files and logs.
public struct S3Keys: Equatable, Sendable, CustomStringConvertible {
    /// The public part.
    public let id: String
    /// The secret part.
    public let secret: String

    /// Creates a value.
    public init(id: String, secret: String) {
        self.id = id
        self.secret = secret
    }

    /// A placeholder.
    public var description: String { "(S3 keys)" }
}

/// Whether Backfetch may open a folder.
public struct FolderAccess: Equatable, Sendable {
    /// What macOS said.
    public enum Answer: Equatable, Sendable {
        /// It can be opened.
        case allowed
        /// It cannot, so every backup would be incomplete.
        case refused
        /// Nobody has answered the question of macOS in time, so every backup would fail.
        case unanswered
    }

    /// The full path.
    public var path: String
    /// What macOS said.
    public var answer: Answer

    /// Creates a value.
    public init(path: String, answer: Answer) {
        self.path = path
        self.answer = answer
    }
}

/// A file or folder in a backup.
public struct BackedUpItem: Equatable, Sendable {
    /// What it is.
    public enum Kind: Equatable, Sendable {
        /// An ordinary file.
        case file
        /// A folder.
        case folder
        /// Anything else, such as a symbolic link.
        case other
    }

    /// The full path.
    public var path: String
    /// What it is.
    public var kind: Kind
    /// In bytes. Nil for anything but a file.
    public var size: Int64?
    /// When it last changed.
    public var modified: Date

    /// Creates a value.
    public init(path: String, kind: Kind, size: Int64?, modified: Date) {
        self.path = path
        self.kind = kind
        self.size = size
        self.modified = modified
    }
}

/// How far a restore has got.
public struct RestoreProgress: Equatable, Sendable {
    /// Files and folders finished so far.
    public var filesDone: Int
    /// All that will be restored.
    public var totalFiles: Int
    /// Bytes finished so far.
    public var bytesDone: Int64
    /// All bytes that will be restored.
    public var totalBytes: Int64

    /// Creates a value.
    public init(filesDone: Int, totalFiles: Int, bytesDone: Int64, totalBytes: Int64) {
        self.filesDone = filesDone
        self.totalFiles = totalFiles
        self.bytesDone = bytesDone
        self.totalBytes = totalBytes
    }
}
