import BackfetchCore
import Darwin
import Foundation
import Synchronization

/// Runs restic over all sources.
struct BackupPass: Sendable {
    /// Its ``Repository/shouldStop`` is for looking up files afterwards.
    let repository: Repository
    let configuration: Configuration
    let scan: ICloudScan
    /// When the scan began.
    let start: Date
    /// Left out, because there is no space to download them.
    let tooLarge: [MissedItem]
    let evictions: EvictionQueue
    let system: FileSystem
    /// From ``BackupWatch/floor(freeSpace:)``, or nil if nothing will be downloaded.
    let floor: Int64?
    let freeSpace: @Sendable () -> Int64
    let temporaryFolder: URL
    let onProgress: @Sendable (BackupMessage.Progress) -> Void
    let shouldStop: @Sendable () -> String?

    struct Outcome {
        var result: BackupResult
        var unexpectedOutput: [String]
        /// See ``BackupReport/suggestsDamage``.
        var suggestsDamage: Bool
        /// See ``BackupReport/namesEveryGap(exitCode:)``.
        var namesEveryGap: Bool
        /// The ``FragileFile``s that changed while restic read them.
        var changed: [String] = []
        /// Those for which we do not know.
        var unknown: [String] = []
    }

    /// iCloud changes the ctime when it removes a local copy, and restic would download it again.
    private var ignoresCtime: Bool { !scan.files.isEmpty || !scan.folders.isEmpty }

    func run(parent: ResticArguments.Parent) throws -> Outcome {
        let watch = BackupWatch(now: Self.uptime, floor: floor)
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
        var restic = repository.restic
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
                    if let file = fragileFile(at: path) {
                        state.withLock { $0.fragileFiles[path] = file }
                    }
                    // Removes the local copy, the file itself stays in iCloud. Waits if that falls
                    // behind, which also slows restic down and keeps the disk from filling up.
                    evictions.add(path)
                default: break
                }
            },
            shouldStop: {
                shouldStop()
                    ?? state.withLock {
                        $0.watch.reasonToStop(now: Self.uptime, freeSpace: freeSpace())
                    }
            })
        evictions.finish()

        let (report, files) = state.withLock { ($0.report, $0.fragileFiles) }
        if let reason = exit.stopReason {
            return Outcome(
                result: .failed(reason: reason), unexpectedOutput: report.unrecognized,
                suggestsDamage: report.suggestsDamage, namesEveryGap: false)
        }
        let vanished = report.pathsToCheck.filter(Self.isGone)
        var outcome = Outcome(
            result: report.result(exitCode: exit.code, vanished: vanished),
            unexpectedOutput: report.unrecognized, suggestsDamage: report.suggestsDamage,
            namesEveryGap: report.namesEveryGap(exitCode: exit.code))
        checkFragileFiles(files, sources: sources, &outcome)
        return outcome
    }

    private static func isGone(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) != 0 && errno == ENOENT
    }

    // MARK: - Files in use

    /// The state of a file that restic has just finished. Nil if it is not a ``FragileFile``, or gone.
    private func fragileFile(at path: String) -> FileState? {
        // Most files are ruled out by their name, without asking the disk.
        guard FragileFile.isFragile(path: path, size: .max) else { return nil }
        var info = stat()
        guard lstat(path, &info) == 0, FragileFile.isFragile(path: path, size: info.st_size)
        else { return nil }
        return system.state(info)
    }

    /// Compares the files with what restic noted before it read them.
    private func checkFragileFiles(
        _ files: [String: FileState], sources: [String], _ outcome: inout Outcome
    ) {
        let id: String
        switch outcome.result {
        case .complete(let snapshotID, _), .incomplete(let snapshotID, _): id = snapshotID
        case .failed: return
        }
        if files.isEmpty { return }
        // If this fails, all of them are unknown.
        let found = (try? repository.files(Array(files.keys), in: id)) ?? []
        let saved = Dictionary(found.map { ($0.path, $0) }) { first, _ in first }
        let iCloudFiles = Set(scan.files.map(\.path))
        // If a source is gone as well, perhaps its disk was unplugged and nothing was deleted.
        let canExcuse = !sources.contains(where: Self.isGone)
        var vanished: [String] = []
        for (path, now) in files.sorted(by: { $0.key < $1.key }) {
            let wasInICloud =
                iCloudFiles.contains(path) || scan.folders.contains { path.hasPrefix($0 + "/") }
            if let saved = saved[path],
                !FragileFile.hasChanged(since: saved, now: now, wasInICloud: wasInICloud)
            {
                continue
            }
            if canExcuse, Self.isGone(path) {
                vanished.append(path)
            } else if saved[path] == nil {
                outcome.unknown.append(path)
            } else {
                outcome.changed.append(path)
            }
        }
        outcome.result = outcome.result.withVanished(vanished)
    }

    private struct RunState {
        var report: BackupReport
        var watch: BackupWatch
        var fragileFiles: [String: FileState] = [:]
    }

    /// Stands still while the Mac sleeps, so that a night asleep does not look like a stall.
    private static var uptime: Duration { .seconds(ProcessInfo.processInfo.systemUptime) }
}
