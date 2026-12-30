import Foundation

/// A file whose content was only in iCloud when we looked, before the backup downloaded it.
public struct ICloudFile: Equatable, Sendable {
    /// Full path.
    public var path: String
    /// What the file looked like at that time.
    public var state: FileState

    /// Creates a record.
    public init(path: String, state: FileState) {
        self.path = path
        self.state = state
    }

    /// Why this file must not be evicted, or nil if it may be.
    ///
    /// Evicting removes the local copy, the file itself stays in iCloud. That is only right if there
    /// was no local copy before the backup, and if the file is still the one that was backed up.
    ///
    /// - Parameter now: the file as it is now, or nil if it is gone.
    public func reasonToKeep(now: FileState?) -> EvictionSkipReason? {
        guard state.isICloudOnly else { return .wasLocal }
        guard let now else { return .deleted }
        guard now.isRegularFile, now.size == state.size,
            now.modified.isAboutTheSame(as: state.modified)
        else {
            return .changed
        }
        return now.isICloudOnly ? .alreadyICloudOnly : nil
    }
}

/// The facts about a file that tell whether it has changed and where its content is.
public struct FileState: Equatable, Sendable {
    /// Full size in bytes, also when the content is only in iCloud.
    public var size: Int64
    /// When the content last changed.
    public var modified: Timestamp
    /// When anything about the file last changed, such as its content, name or permissions, and also
    /// whether its content is on this Mac. Programs cannot set this time, called ctime.
    public var changed: Timestamp
    /// False for folders, symlinks and the like.
    public var isRegularFile: Bool
    /// The content is not on this Mac.
    public var isICloudOnly: Bool
    /// The number of the file on its volume. A new file with the same name has another one.
    public var inode: UInt64

    /// Creates a state.
    public init(
        size: Int64, modified: Timestamp, changed: Timestamp, isRegularFile: Bool,
        isICloudOnly: Bool, inode: UInt64
    ) {
        self.size = size
        self.modified = modified
        self.changed = changed
        self.isRegularFile = isRegularFile
        self.isICloudOnly = isICloudOnly
        self.inode = inode
    }
}

/// Why a file was left as it is.
public enum EvictionSkipReason: Equatable, Sendable {
    /// Its content was on this Mac before the backup, so it stays here.
    case wasLocal
    /// It no longer exists.
    case deleted
    /// It is not the same file any more.
    case changed
    /// The backup did not download it, or macOS has evicted it already.
    case alreadyICloudOnly
}
