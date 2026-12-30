import Foundation

/// Builds the arguments for restic, starting with the command.
public enum ResticArguments {
    /// How many files restic reads at the same time. This is also its default, but ``DownloadPlan``
    /// relies on it.
    static let parallelReads = 2

    /// What restic compares the files with.
    public enum Parent: Equatable, Sendable {
        /// The snapshot with this ID. It has to exist, or restic fails.
        case snapshot(String)
        /// Nothing, so that restic reads every file.
        case nothing
    }

    /// Arguments for a backup. restic has to run with ``timeZone``.
    ///
    /// - Parameters:
    ///   - sources: absolute paths.
    ///   - host: always the same name for this Mac, whatever the Mac is called at the moment.
    ///   - time: when we began to look at files, to be saved as the time of the snapshot. By default
    ///     it would be when restic starts, and ``UnnoticedChange`` would miss changes in between.
    ///   - parent: from ``Snapshot/parent(from:host:now:)``, or a reduced copy of that.
    ///   - exclusions: complete arguments, such as `--exclude …`.
    ///   - ignoreCtime: needed if some files are only in iCloud, which changes the ctime of a file
    ///     when it removes the local copy. Without this option each of them would be downloaded
    ///     again. With it, restic does not notice a change that keeps both size and time, so leave it
    ///     off where possible.
    public static func backup(
        sources: [String], host: String, time: Date, parent: Parent, exclusions: [String],
        ignoreCtime: Bool
    ) -> [String] {
        let parentArguments =
            switch parent {
            case .snapshot(let id): ["--parent", id]
            case .nothing: ["--force"]
            }
        return ["backup", "--json", "-vv"] + (ignoreCtime ? ["--ignore-ctime"] : [])
            + ["--host", host, "--tag", Retention.tag, "--time", text(time)]
            + ["--read-concurrency", "\(parallelReads)"]
            + parentArguments + exclusions + ["--"] + sources
    }

    /// restic adds this tag to every snapshot that `rewrite` makes.
    static let rewriteTag = "rewrite"
    /// 2000-01-01 in UTC. Older than every backup, so that a reduced parent that a crash leaves behind is
    /// never what restic calls "latest".
    static let reducedParentTime = Date(timeIntervalSince1970: 946_684_800)

    /// Arguments that copy a snapshot without some of its files. With the copy as parent, restic reads
    /// these files in full, as it does with all that are new. The snapshot itself stays as it is. restic
    /// has to run with ``timeZone``.
    ///
    /// - Parameters:
    ///   - parent: the full ID.
    ///   - excludeFile: a file with one ``ResticPattern/fileLine(for:)`` per path.
    public static func reduce(parent: String, excludeFile: String) -> [String] {
        [
            "rewrite", "--exclude-file", excludeFile, "--new-time", text(reducedParentTime), "--",
            parent,
        ]
    }

    /// The value of `TZ` for ``backup(sources:host:time:parent:exclusions:ignoreCtime:)`` and
    /// ``reduce(parent:excludeFile:)``. `--time` is in local time, where one hour in autumn exists
    /// twice.
    public static let timeZone = "UTC"

    private static func text(_ time: Date) -> String {
        let fullSeconds = Date(timeIntervalSince1970: time.timeIntervalSince1970.rounded(.down))
        return fullSeconds.formatted(
            .iso8601.year().month().day().dateTimeSeparator(.space)
                .time(includingFractionalSeconds: false))
    }

    /// Arguments for a restore.
    ///
    /// - Parameters:
    ///   - snapshotID: the snapshot to restore from.
    ///   - includeFile: a file with one ``ResticPattern/fileLine(for:)`` per requested path.
    ///   - target: the folder to restore into.
    ///   - isDryRun: only finds out how large everything is, and writes nothing.
    public static func restore(
        snapshotID: String, includeFile: String, target: String, isDryRun: Bool = false
    ) -> [String] {
        [
            // Without having written anything, there is nothing to verify, and restic refuses both together.
            "restore", "--json", isDryRun ? "--dry-run" : "--verify", "--overwrite", "never",
            "--include-file", includeFile, "--target", target, "--", snapshotID,
        ]
    }
}
