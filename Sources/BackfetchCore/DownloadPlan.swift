import Foundation

/// Decides which iCloud-only files a backup can download without filling this Mac's disk, so that one
/// file that is too large does not stop the backup of all others.
///
/// Files are evicted as soon as restic has finished them: the local copy is removed, the file itself
/// stays in iCloud. So not all have to fit at once, but the largest few do.
public struct DownloadPlan: Sendable {
    /// Those that restic reads at the same time, and one that is finished but still being evicted.
    private static let localAtOnce = ResticArguments.parallelReads + 1

    /// The files that have to be downloaded as far as we know, largest first.
    private var files: [ICloudFile]
    private let freeSpace: Int64
    /// With less free space, nothing is downloaded. This is more than ``BackupWatch/floor``, so that a little
    /// that something else writes meanwhile does not stop the backup of all other files.
    public static let floor = BackupWatch.floor + 1_000_000_000
    /// Whether another backup may download at the same time.
    private let isShared: Bool
    /// What downloads may use. The rest of the space above ``floor`` is for small files and for
    /// restic's temporary files.
    private let limit: Int64
    /// Files up to this size are not counted. There is room for them besides the large ones.
    private let smallSize: Int64

    /// Creates a plan that treats every file as one that has to be downloaded.
    ///
    /// - Parameters:
    ///   - files: from the scan before the backup.
    ///   - freeSpace: bytes free on this Mac now.
    ///   - isShared: whether there is a second place, whose backup may download at the same time. Each then uses
    ///     only half of the space.
    public init(files: [ICloudFile], freeSpace: Int64, isShared: Bool = false) {
        // An empty file needs no space, so it must neither be left out nor count as a download.
        self.files = files.filter { $0.state.size > 0 }.sorted { $0.state.size > $1.state.size }
        self.freeSpace = freeSpace
        self.isShared = isShared
        let room = max(0, freeSpace - Self.floor) / (isShared ? 2 : 1)
        limit = room / 100 * 85
        smallSize = room / 100 * 5
    }

    /// The files to look up in the parent snapshot, because restic does not read a file that has not
    /// changed since. Empty if everything fits anyway, which saves the time.
    public var filesToLookUp: [ICloudFile] { leftOutCount == 0 ? [] : Array(large) }

    /// Takes the files off the list that restic will not read.
    ///
    /// - Parameter saved: what the parent snapshot contains of ``filesToLookUp``.
    public mutating func skipUnchanged(since saved: [SnapshotFile]) {
        // By bytes, as in restic. For Swift, both Unicode forms of an umlaut are equal.
        let saved = Dictionary(saved.map { (Array($0.path.utf8), $0) }) { first, _ in first }
        files.removeAll { saved[Array($0.path.utf8)]?.isUnchanged($0.state) ?? false }
    }

    /// The files that this backup has to leave out, with the reason for the user.
    public var leftOut: [MissedItem] {
        files.prefix(leftOutCount).map { MissedItem(path: $0.path, reason: reason(for: $0)) }
    }

    /// Whether any file is left that may be downloaded.
    public var hasDownloads: Bool { leftOutCount < files.count }

    private var large: ArraySlice<ICloudFile> { files.prefix { $0.state.size > smallSize } }

    /// Leaves out the largest first, until any files that are here at the same time fit together. What
    /// would fit alone gets its turn in a later backup, when the others are unchanged.
    private var leftOutCount: Int {
        let sizes = large.map { Double($0.state.size) }
        return sizes.indices.first { start in
            sizes[start...].prefix(Self.localAtOnce).reduce(0, +) <= Double(limit)
        } ?? sizes.count
    }

    private func reason(for file: ICloudFile) -> String {
        let start =
            "It is only in iCloud and has to be downloaded for the backup, which needs "
            + "\(Self.text(file.state.size)) of space. This Mac has \(Self.text(freeSpace)) free, "
        // Only if that would be enough. Otherwise the user would give up a place for nothing.
        let half =
            isShared && file.state.size <= limit * 2
            ? " With two backup places, each backup uses only half of the space." : ""
        return file.state.size > limit
            ? start
                + "and the backup may use \(Self.text(limit)) of that.\(half) Free up some space."
            : start + "but not enough for this file together with the other large ones. The next "
                + "backup tries again."
    }

    /// Always in English, like the rest of the message.
    private static func text(_ bytes: Int64) -> String {
        bytes.formatted(.byteCount(style: .file).locale(Locale(identifier: "en_US")))
    }
}
