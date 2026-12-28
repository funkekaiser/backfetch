import Foundation

/// A snapshot in the repository.
public struct Snapshot: Equatable, Sendable {
    /// restic's full ID. Changing the tags of a snapshot gives it a new one.
    public var id: String
    /// When the backup began to look at files. Later changes may not be in it.
    public var time: Date
    /// When the backup ended, if restic noted it.
    public var end: Date?
    /// The host name given to the backup.
    public var host: String
    /// The folders that were backed up.
    public var paths: [String]
    /// restic's tags.
    public var tags: [String]
    /// The ID of the snapshot that this one was made from by `restic rewrite` or `restic tag`.
    public var original: String?

    /// Creates a snapshot value.
    public init(
        id: String, time: Date, end: Date? = nil, host: String, paths: [String], tags: [String],
        original: String? = nil
    ) {
        self.id = id
        self.time = time
        self.end = end
        self.host = host
        self.paths = paths
        self.tags = tags
        self.original = original
    }

    /// Whether it is a backup that Backfetch made.
    public var isOurs: Bool { tags.contains(Retention.tag) && !isReducedParent }
    /// Whether Backfetch made it and nothing was missed. It says nothing about damage.
    public var isComplete: Bool { isOurs && tags.contains(Retention.complete) }

    /// Whether it is the copy of a parent that ``ResticArguments/reduce(parent:excludeFile:)`` makes. It
    /// lacks files on purpose and is not a backup, although it has the tags of one.
    public var isReducedParent: Bool {
        tags.contains(ResticArguments.rewriteTag) && time == ResticArguments.reducedParentTime
    }

    /// Reads the output of `restic snapshots --json`.
    ///
    /// Throws if anything in it cannot be read. Leaving out one snapshot could mean a wrong parent,
    /// or a user who believes that a backup is gone.
    public static func list(fromJSON json: String) throws -> [Snapshot] {
        try JSONDecoder().decode([Entry].self, from: Data(json.utf8)).map { entry in
            guard let time = Timestamp.parts(ofRFC3339: entry.time) else {
                throw DecodingError.dataCorrupted(
                    .init(
                        codingPath: [],
                        debugDescription: "snapshot \(entry.id) has the date \(entry.time)"))
            }
            return Snapshot(
                id: entry.id, time: Timestamp.date(time),
                end: entry.summary?.backupEnd.flatMap(Timestamp.parts).map(Timestamp.date),
                host: entry.hostname ?? "", paths: entry.paths, tags: entry.tags ?? [],
                original: entry.original)
        }
    }

    /// The snapshot that the next backup is compared with: the newest one that Backfetch made, or none.
    ///
    /// It may be incomplete: restic reads in full what is missing from it. With an older parent, one file
    /// that can never be read would make every backup download the same new iCloud-only files again.
    ///
    /// Snapshots of other hosts do not count. A date in the future means that the clock was wrong
    /// at some point. Such a snapshot is only used if there is no other, or it would stay the parent for
    /// years.
    public static func parent(from snapshots: [Snapshot], host: String, now: Date) -> Snapshot? {
        let ours = snapshots.filter { $0.isOurs && $0.host == host }
        let past = ours.filter { $0.time <= now }
        return (past.isEmpty ? ours : past).max { $0.time < $1.time }
    }

    /// Reduced copies of a parent that a crash left behind. Nothing is lost with them, because the
    /// snapshot that each was made from is still there and contains everything that the copy does.
    public static func leftovers(in snapshots: [Snapshot]) -> [Snapshot] {
        let ids = Set(snapshots.map(\.id))
        return snapshots.filter {
            $0.isReducedParent && $0.original.map(ids.contains) == true
        }
    }

    private struct Entry: Decodable {
        var id: String
        var time: String
        var paths: [String]
        // restic leaves these out when they are empty.
        var hostname: String?
        var tags: [String]?
        var original: String?
        // Older versions of restic did not write this.
        var summary: Summary?
    }

    private struct Summary: Decodable {
        var backupEnd: String?
        private enum CodingKeys: String, CodingKey { case backupEnd = "backup_end" }
    }
}
