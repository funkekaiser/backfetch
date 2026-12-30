import BackfetchCore
import Darwin
import Foundation
import Synchronization

/// Runs restic over all sources.
struct BackupPass: Sendable {
    let restic: ResticRunner
    let configuration: Configuration
    let scan: ICloudScan
    /// When the scan began.
    let start: Date
    /// Left out, because there is no space to download them.
    let tooLarge: [MissedItem]
    let evictions: EvictionQueue
    let system: FileSystem
    /// Whether restic may download anything.
    let isDownloading: Bool
    let freeSpace: @Sendable () -> Int64
    /// The space on the backup disk, or nil if it cannot be measured, as for a server.
    let backupDisk: @Sendable () -> FullDisk.Space?
    let temporaryFolder: URL
    let onProgress: @Sendable (BackupMessage.Progress) -> Void
    let shouldStop: @Sendable () -> String?

    struct Outcome {
        var result: BackupResult
        /// See ``BackupReport/suggestsDamage``.
        var suggestsDamage: Bool
        /// The ``FragileFile``s that were in use.
        var inUse: [String] = []
    }

    /// iCloud changes the ctime when it removes a local copy, and restic would download it again.
    private var ignoresCtime: Bool { !scan.files.isEmpty || !scan.folders.isEmpty }

    func run(parent: ResticArguments.Parent) throws -> Outcome {
        let watch = BackupWatch(now: Self.uptime, isDownloading: isDownloading)
        if let reason = watch.reasonToStop(now: Self.uptime, freeSpace: freeSpace()) {
            throw NotStarted(description: reason)
        }
        // restic always reads what it is given as a source, whatever the exclusions say.
        let leftOut = tooLarge.map(\.path)
        let sources = configuration.sources.filter { !leftOut.contains($0) }
        if sources.isEmpty, let first = tooLarge.first {
            throw NotStarted(description: "“\(first.path)” cannot be backed up. \(first.reason)")
        }
        let exclusions = configuration.exclusions.flatMap(\.resticArguments)
        guard !leftOut.isEmpty else {
            return try run(sources, exclusions: exclusions, parent: parent, watch: watch)
        }
        return try Repository.withPatternFile(for: leftOut, in: temporaryFolder) { file in
            try run(
                sources, exclusions: exclusions + ["--exclude-file", file.path], parent: parent,
                watch: watch)
        }
    }

    private func run(
        _ sources: [String], exclusions: [String], parent: ResticArguments.Parent,
        watch: BackupWatch
    ) throws -> Outcome {
        var restic = restic
        restic.environment["TZ"] = ResticArguments.timeZone
        let state = Mutex(RunState(report: BackupReport(sources: sources), watch: watch))
        let exit = try restic.run(
            ResticArguments.backup(
                sources: sources, host: configuration.host, time: start, parent: parent,
                exclusions: exclusions, ignoreCtime: ignoresCtime),
            onLine: { line in
                let message = BackupMessage(line: line)
                state.withLock {
                    $0.report.record(message)
                    $0.watch.record(message, now: Self.uptime)
                }
                switch message {
                case .progress(let progress): onProgress(progress)
                // An unchanged file was not downloaded by us. If it is here now, the user wanted it.
                case .finished(let path, let change) where change != .unchanged:
                    // Now, because what happens to it later does not matter.
                    if isInUse(path) { state.withLock { $0.inUse.append(path) } }
                    // Removes the local copy, the file itself stays in iCloud. Waits if that falls
                    // behind, which also slows restic down and keeps the disk from filling up.
                    evictions.add(path)
                default: break
                }
            },
            shouldStop: {
                shouldStop()
                    ?? state.withLock {
                        $0.watch.reasonToStop(
                            now: Self.uptime, freeSpace: freeSpace(), backupDisk: backupDisk())
                    }
            })
        evictions.finish()

        let (report, inUse) = state.withLock { ($0.report, $0.inUse) }
        // The stop can come when the snapshot is saved already. restic then ends with 130 instead of 0 if it is
        // still removing its lock, or instead of 3, if it said something that we do not understand. Without a
        // snapshot, the backup has failed with any code.
        let wasStoppedLate = exit.stopReason != nil && exit.code == 130
        let exitCode = wasStoppedLate ? (report.hasUnclearOutput ? 3 : 0) : exit.code
        let vanished = report.pathsToCheck.filter(Self.isGone)
        var result = report.result(exitCode: exitCode, vanished: vanished)
        if let reason = exit.stopReason, case .failed = result { result = .failed(reason: reason) }
        return Outcome(
            result: result,
            suggestsDamage: report.suggestsDamage, inUse: inUse.sorted())
    }

    private static func isGone(_ path: String) -> Bool {
        var info = stat()
        // The second if a file is now where its folder was.
        return lstat(path, &info) != 0 && (errno == ENOENT || errno == ENOTDIR)
    }

    /// Whether restic has just finished a ``FragileFile`` that has changed since the backup began.
    private func isInUse(_ path: String) -> Bool {
        // Most files are ruled out by their name, without asking the disk.
        guard FragileFile.isFragile(path: path, size: .max) else { return false }
        var info = stat()
        guard lstat(path, &info) == 0, FragileFile.isFragile(path: path, size: info.st_size)
        else { return false }
        let wasInICloud =
            scan.files.contains { $0.path == path }
            || scan.folders.contains { path.hasPrefix($0 + "/") }
        return FragileFile.isInUse(system.state(info), start: start, wasInICloud: wasInICloud)
    }

    private struct RunState {
        var report: BackupReport
        var watch: BackupWatch
        var inUse: [String] = []
    }

    /// Stands still while the Mac sleeps, so that a night asleep does not look like a stall.
    private static var uptime: Duration { .seconds(ProcessInfo.processInfo.systemUptime) }
}
