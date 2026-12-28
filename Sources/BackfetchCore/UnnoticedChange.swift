import Foundation

/// Finds files that may have changed since the parent snapshot although restic would not notice it.
///
/// Some programs change a file and then set its time back. While some files are only in iCloud, restic
/// compares only size, time and inode (`--ignore-ctime`), takes such a file for unchanged, and saves
/// the new ctime with the old content. After that, restic could not tell any more, even if it compared
/// the ctime again. So this is also needed when nothing is only in iCloud now. The ctime is the only
/// trace, because programs cannot set it.
public struct UnnoticedChange: Sendable {
    private let start: FileState.Timestamp
    private let end: FileState.Timestamp
    /// Prepares the comparison with the parent snapshot, whichever backup made it. What backups without
    /// a usable snapshot have missed since then is therefore found as well.
    ///
    /// - Parameters:
    ///   - parentStart: when the backup that made the parent began to look at files. If that is in the
    ///     future, the clock was wrong, and every file counts.
    ///   - parentEnd: when it ended, if known.
    public init(parentStart: Date, parentEnd: Date?, now: Date) {
        start =
            parentStart > now
            ? .init(seconds: .min, nanoseconds: 0) : .init(roundingDown: parentStart)
        end = .init(roundingDown: (parentEnd ?? .distantFuture) + 1)
    }

    /// Whether a file has to be read to be sure. Also true for harmless changes, such as new
    /// permissions, which look the same.
    ///
    /// - Parameters:
    ///   - modified: the time that programs can set.
    ///   - changed: the ctime.
    public func isPossible(
        modified: FileState.Timestamp, changed: FileState.Timestamp
    ) -> Bool {
        guard changed >= start else { return false }
        // An ordinary change sets both times to the same moment. After the end of the parent, that is a
        // time that the parent cannot have, so restic notices it by itself. If they differ, the file
        // could have had a time in the future when the parent was made, and still have it.
        return !(modified > end && modified == changed)
    }
}
