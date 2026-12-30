import Foundation

/// A file in a snapshot, with what restic compares to tell whether it has changed.
public struct SnapshotFile: Equatable, Sendable {
    /// Full path.
    public var path: String
    /// Size in bytes.
    public var size: Int64
    /// When the content last changed.
    public var modified: Timestamp
    /// The number of the file on its volume.
    public var inode: UInt64

    /// Reads one line of `restic ls --json`. Nil for anything that is not a file, and also if
    /// something is missing: then the file counts as not saved.
    ///
    /// - Parameter isWanted: gets the path. Nil is returned for all others, and much sooner, because
    ///   reading the times takes far longer than the rest.
    public init?(line: String, isWanted: (String) -> Bool = { _ in true }) {
        guard let node = try? JSONDecoder().decode(Node.self, from: Data(line.utf8)),
            node.type == "file", isWanted(node.path), let modified = Timestamp(rfc3339: node.mtime)
        else { return nil }
        path = node.path
        size = node.size
        inode = node.inode
        self.modified = modified
    }

    /// Whether restic takes this file for unchanged with `--ignore-ctime`, and so does not read it. It
    /// has to be the same rule, or restic would start a download that we did not expect.
    public func isUnchanged(_ now: FileState) -> Bool {
        now.isRegularFile && now.size == size && now.modified == modified && now.inode == inode
    }

    private struct Node: Decodable {
        var type: String
        var path: String
        var size: Int64
        var mtime: String
        var inode: UInt64
    }
}
