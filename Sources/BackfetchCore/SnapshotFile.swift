import Foundation

/// A file in a snapshot, with what restic compares to tell whether it has changed.
public struct SnapshotFile: Equatable, Sendable {
    /// Full path.
    public var path: String
    /// Size in bytes.
    public var size: Int64
    /// When the content last changed.
    public var modified: FileState.Timestamp
    /// The ctime, see ``FileState/changed``.
    public var changed: FileState.Timestamp
    /// The number of the file on its volume.
    public var inode: UInt64

    /// Reads one line of `restic ls --json`. Nil for anything that is not a file, and also if
    /// something is missing: then the file counts as not saved.
    ///
    /// - Parameter isWanted: gets the path. Nil is returned for all others, and much sooner, because
    ///   reading the times takes far longer than the rest.
    public init?(line: String, isWanted: (String) -> Bool = { _ in true }) {
        guard let node = try? JSONDecoder().decode(Node.self, from: Data(line.utf8)),
            node.type == "file", isWanted(node.path), let modified = Self.time(node.mtime),
            let changed = Self.time(node.ctime)
        else { return nil }
        path = node.path
        size = node.size
        inode = node.inode
        self.modified = modified
        self.changed = changed
    }

    private static func time(_ text: String) -> FileState.Timestamp? {
        Timestamp.parts(ofRFC3339: text).map {
            .init(seconds: Int($0.seconds.timeIntervalSince1970), nanoseconds: $0.nanoseconds)
        }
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
        var ctime: String
        var inode: UInt64
    }
}

/// Reads the times that restic writes.
enum Timestamp {
    /// Foundation's own parser wants to know beforehand whether there are fractions of a second.
    /// restic writes between none and nine digits.
    static func parts(ofRFC3339 text: String) -> (seconds: Date, nanoseconds: Int)? {
        let format = /(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(?:\.(\d{1,9}))?(Z|[+-]\d\d:\d\d)/
        guard let match = text.wholeMatch(of: format),
            let seconds = try? Date("\(match.1)\(match.3)", strategy: .iso8601)
        else { return nil }
        let digits = (match.2 ?? "").padding(toLength: 9, withPad: "0", startingAt: 0)
        return Int(digits).map { (seconds, $0) }
    }

    /// As exact as `Date` allows, which is about 100 nanoseconds.
    static func date(_ parts: (seconds: Date, nanoseconds: Int)) -> Date {
        parts.seconds.addingTimeInterval(Double(parts.nanoseconds) / 1_000_000_000)
    }
}
