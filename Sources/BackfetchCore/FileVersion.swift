import Foundation

/// One version of a file, with a backup that has it.
public struct FileVersion: Equatable, Sendable {
    /// The file as it is in that backup.
    public var file: BackedUpItem
    /// The newest complete backup with this version, or the newest one if none of them is complete.
    public var snapshot: Snapshot
    /// Whether the copy may be a mixture of old and new, because the file may have been in use, see
    /// ``FragileFile``. Which file it was is not saved, so this means all files of that kind in an incomplete
    /// backup.
    public var mayBeUnusable: Bool

    /// Creates a value.
    public init(file: BackedUpItem, snapshot: Snapshot) {
        self.file = file
        self.snapshot = snapshot
        mayBeUnusable =
            !snapshot.isComplete && FragileFile.isFragile(path: file.path, size: file.size ?? 0)
    }
}

/// What a search for all versions of a file has found.
public struct FileVersions: Equatable, Sendable {
    /// The different ones, newest first.
    public var versions: [FileVersion]
    /// How many backups could not be searched, because they are damaged or were removed meanwhile.
    public var unsearched: Int

    /// Creates a value.
    public init(versions: [FileVersion], unsearched: Int) {
        self.versions = versions
        self.unsearched = unsearched
    }
}

/// How far the search for all versions of a file has got.
public struct SearchProgress: Equatable, Sendable {
    /// Backups searched, or versions compared so far.
    public var done: Int
    /// All that will be.
    public var total: Int
    /// Whether the search is over, and versions that look the same are compared.
    public var isComparing: Bool

    /// Creates a value.
    public init(done: Int, total: Int, isComparing: Bool = false) {
        self.done = done
        self.total = total
        self.isComparing = isComparing
    }
}

/// A file as it is in one backup, to find out in which backups it is the same.
public struct FileCopy: Equatable, Sendable {
    /// The backup.
    public var snapshot: Snapshot
    /// The file.
    public var file: BackedUpItem
    /// Tells apart what size and date do not.
    let traces: FileTraces

    /// Reads the output of `restic find --json`: this file in each of these backups that has it.
    ///
    /// Throws if something in it cannot be read. Left out, a version would seem not to exist.
    public static func list(
        fromJSON json: String, path: String, in snapshots: [Snapshot]
    ) throws -> [FileCopy] {
        let decoder = JSONDecoder()
        return try decoder.decode([Found].self, from: Data(json.utf8)).flatMap { found in
            guard let snapshot = snapshots.first(where: { $0.id == found.snapshot }) else {
                throw DecodingError.dataCorrupted(
                    .init(codingPath: [], debugDescription: "unknown snapshot \(found.snapshot)"))
            }
            // By bytes, as in restic. For Swift, both Unicode forms of an umlaut are equal.
            return try found.matches
                .filter { $0.type == "file" && $0.path.utf8.elementsEqual(path.utf8) }
                .map { match in
                    guard let traces = FileTraces(match.node) else {
                        throw DecodingError.dataCorrupted(
                            .init(
                                codingPath: [],
                                debugDescription: "\(path) has the date \(match.node.mtime)"))
                    }
                    return FileCopy(
                        snapshot: snapshot,
                        file: .init(
                            path: path, kind: .file, size: traces.size,
                            modified: traces.modified.date),
                        traces: traces)
                }
        }
    }

    /// Copies of which size and date say that they are the same, but other traces that they may not be. Their
    /// contents have to be compared. One for all that are certainly the same.
    ///
    /// Some programs set the date of a file back after a change. Moving a file to iCloud leaves the same traces,
    /// so without the comparison, versions would be hidden or listed twice.
    public static func unclear(in copies: [FileCopy]) -> [FileCopy] {
        Dictionary(grouping: copies, by: \.look).values.flatMap { same in
            let different = Dictionary(grouping: same, by: \.state).values.compactMap(\.first)
            return different.count > 1 ? different : []
        }
    }

    /// The contents of this file.
    ///
    /// - Parameter tree: the output of `restic cat tree` for the folder that the file is in.
    /// - Returns: the IDs of its parts, which are the same only for the same contents. Nil if they are not known.
    public func content(inTree tree: String) -> [String]? {
        guard let tree = try? JSONDecoder().decode(Tree.self, from: Data(tree.utf8)) else {
            return nil
        }
        // Not by the name, which restic writes there in another way. Several files with the same traces are
        // one file with several names.
        let contents = Set(
            tree.nodes.filter {
                // Reading the times takes far longer than the rest.
                $0.node.inode == traces.inode && $0.node.size ?? 0 == traces.size
                    && FileTraces($0.node) == traces
            }
            .map { $0.content ?? [] })
        return contents.count == 1 ? contents.first : nil
    }

    /// The different versions, newest first.
    ///
    /// - Parameter contents: for the ``unclear(in:)`` copies, by the ID of the backup. What is missing counts as
    ///   a version of its own.
    public static func versions(
        _ copies: [FileCopy], contents: [String: [String]]
    ) -> [FileVersion] {
        var contentOfState: [State: [String]] = [:]
        for copy in copies {
            if let content = contents[copy.snapshot.id] { contentOfState[copy.state] = content }
        }
        let unclear = Set(unclear(in: copies).map(\.state))
        return Dictionary(grouping: copies) { copy in
            let content = contentOfState[copy.state]
            return Version(
                look: copy.look, content: content,
                state: unclear.contains(copy.state) && content == nil ? copy.state : nil)
        }
        .values.compactMap { same in
            let newestFirst = same.sorted { $0.snapshot.time > $1.snapshot.time }
            // The same version can be a bad copy in an incomplete backup.
            return newestFirst.first(where: \.snapshot.isComplete) ?? newestFirst.first
        }
        .sorted { $0.snapshot.time > $1.snapshot.time }
        .map { FileVersion(file: $0.file, snapshot: $0.snapshot) }
    }

    /// What the user sees of a version.
    private var look: Look { Look(size: traces.size, modified: traces.modified) }

    private var state: State {
        // After a change during the backup, restic can have saved the new traces with the old contents.
        let isCertain = traces.changed.map { $0.date < snapshot.time } ?? false
        return State(traces: traces, uncertain: isCertain ? nil : snapshot.id)
    }

    private struct Look: Hashable {
        var size: Int64
        var modified: FileState.Timestamp
    }

    private struct State: Hashable {
        var traces: FileTraces
        var uncertain: String?
    }

    private struct Version: Hashable {
        var look: Look
        var content: [String]?
        var state: State?
    }

    private struct Found: Decodable {
        var snapshot: String
        var matches: [Match]
    }

    private struct Match: Decodable {
        var path: String
        var type: String
        var node: Node

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            path = try values.decode(String.self, forKey: .path)
            type = try values.decode(String.self, forKey: .type)
            node = try Node(from: decoder)
        }

        private enum CodingKeys: String, CodingKey { case path, type }
    }

    private struct Tree: Decodable {
        var nodes: [Entry]
    }

    private struct Entry: Decodable {
        var content: [String]?
        var node: Node

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            content = try values.decodeIfPresent([String].self, forKey: .content)
            node = try Node(from: decoder)
        }

        private enum CodingKeys: String, CodingKey { case content }
    }
}

/// What restic writes about a file besides its name and contents.
private struct Node: Decodable {
    var mtime: String
    // restic leaves out what is empty.
    var ctime: String?
    var size: Int64?
    var inode: UInt64?
}

/// The same with times that can be compared.
struct FileTraces: Hashable {
    var modified: FileState.Timestamp
    var changed: FileState.Timestamp?
    var size: Int64
    var inode: UInt64?

    fileprivate init?(_ node: Node) {
        func time(_ text: String) -> FileState.Timestamp? {
            Timestamp.parts(ofRFC3339: text).map {
                .init(seconds: Int($0.seconds.timeIntervalSince1970), nanoseconds: $0.nanoseconds)
            }
        }
        guard let modified = time(node.mtime) else { return nil }
        self.modified = modified
        changed = node.ctime.flatMap(time)
        size = node.size ?? 0
        inode = node.inode
    }
}
