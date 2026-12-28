import BackfetchCore
import Darwin
import Foundation

/// One backup from start to end. This is what the background job runs.
public struct BackupJob: Sendable {
    /// Our folder with the configuration, the status and the lock.
    public var store: JSONStore
    /// Where the recovery key and the storage keys are.
    public var secrets: any SecretStore
    /// The restic program.
    public var restic: URL
    /// restic's cache.
    public var cacheDirectory: URL
    /// The full path of the home folder, for the ``Selection`` in the settings.
    public var home: String

    var iCloud = FileSystem.real
    var eviction = Eviction()
    /// Bytes free on this Mac.
    var freeSpace: @Sendable () -> Int64 = { Self.measureFreeSpace() }
    /// Where restic puts temporary files.
    var temporaryFolder = FileManager.default.temporaryDirectory
    /// How many seconds a folder may take to answer.
    var folderLimit: TimeInterval = 60
    /// How many seconds longer than all others the short steps that finish a backup may take after a stop.
    /// Together with ending restic, it has to stay well below the 60 seconds after which macOS kills us.
    var stopGrace: TimeInterval = 20
    /// The clock.
    var now: @Sendable () -> Date = { .now }

    /// Creates a job. Nothing is started yet.
    public init(
        store: JSONStore, secrets: any SecretStore, restic: URL, cacheDirectory: URL, home: String
    ) {
        self.store = store
        self.secrets = secrets
        self.restic = restic
        self.cacheDirectory = cacheDirectory
        self.home = home
    }

    /// Makes a backup, now and then tidies up, and saves the status. Blocks the calling thread.
    ///
    /// Throws only if no attempt was made or its result could not be saved: when another backup is
    /// running, or when our own files cannot be read or written. Everything else is an outcome.
    ///
    /// - Parameters:
    ///   - onProgress: gets each new phase and restic's counters. Never called twice at the same time.
    ///   - shouldStop: asked about once a second, from several threads. A returned reason stops the backup,
    ///     which has then failed. Once there is a snapshot, it only stops the tidy-up, which stays due, unless
    ///     the destination no longer answers.
    public func run(
        onProgress: @escaping @Sendable (BackupProgress) -> Void = { _ in },
        shouldStop: @escaping @Sendable () -> String? = { nil }
    ) throws -> Status {
        let start = now()
        let stop = StopRequest(grace: stopGrace, shouldStop)
        return try BackupLock.run(in: store, now: start) { interrupted in
            let progress = ProgressReport(store: store, onProgress: onProgress)
            defer { progress.end() }
            progress.enter(.preparing)
            var status = try readStatus(now: start)
            if let interrupted {
                status.recordCutShort(start: interrupted.start ?? start)
                // Now, because this run could be cut short as well.
                try store.write(status, to: FileName.status)
            }
            guard let configuration = try store.read(Configuration.self, from: FileName.config)
            else { throw NotSetUp() }

            let backup: FinishedBackup?
            var attempt = Status.Attempt(start: start, end: start, outcome: .waitingForDisk)
            do {
                backup = try backUp(
                    configuration, start: start, status: &status, progress: progress, stop: stop)
                if let backup {
                    attempt.outcome = .init(backup.result, isDamaged: status.damage != nil)
                }
            } catch RepositoryError.restic(.stopped, let reason?) {
                backup = nil
                attempt.outcome = .failed(reason: reason)
            } catch {
                backup = nil
                attempt.outcome = .failed(reason: "\(error)")
            }
            attempt.end = now()
            // Now, because the tidy-up can take hours, and this run could be cut short in it.
            try save(status, with: attempt)
            if let backup {
                finish(
                    backup, configuration, status: &status, attempt: &attempt, progress: progress,
                    stop: stop)
            }
            return try save(status, with: attempt)
        }
    }

    /// If the file cannot be used, it is kept under another name, and we begin with an empty status, or there
    /// would never be a backup again. The tidy-up is then due, so the repository is checked at once. Known
    /// damage is taken over if at least that can be read, as in a status from another version.
    private func readStatus(now: Date) throws -> Status {
        do {
            return try store.read(Status.self, from: FileName.status) ?? Status()
        } catch is UnreadableFile {
            let record = try? store.read(Status.CheckRecord.self, from: FileName.status)
            let status = record.map(Status.init) ?? Status()
            try store.putAside(FileName.status, now: now)
            // Now, because this run could be cut short.
            try store.write(status, to: FileName.status)
            return status
        }
    }

    /// Saves the status with this attempt. The caller goes on with the one without it, because the
    /// check can still change what came of the attempt.
    @discardableResult
    private func save(_ status: Status, with attempt: Status.Attempt) throws -> Status {
        var status = status
        status.record(attempt)
        try store.write(status, to: FileName.status)
        return status
    }

    /// A backup for which restic was started.
    private struct FinishedBackup {
        var repository: Repository
        /// The time of its snapshot.
        var time: Date
        /// What came of the files that restic was told to read.
        var resticResult: BackupResult
        /// Files that restic was not told to read, because there is no space to download them, and
        /// files that were in use, or may have been.
        var gaps: [MissedItem] = []
        /// Whether ``result`` names everything that may be missing.
        var namesEveryGap = false
        var isBackupDiskFull = false

        var result: BackupResult { resticResult.withGaps(gaps) }
    }

    /// Returns nil if the backup disk is not connected.
    private func backUp(
        _ configuration: Configuration, start: Date, status: inout Status,
        progress: ProgressReport, stop: StopRequest
    ) throws -> FinishedBackup? {
        // Before anything else: restic would remove the lock of a backup that runs on another Mac with the
        // same name, or in another account, and `prune` would then delete what it has just saved.
        guard try configuration.host == ThisMac.id() else { throw SettingsFromElsewhere() }
        let configuration = try applyingSelection(of: configuration, stop: stop)
        try configuration.validate()
        var connection = Connection(
            store: store, secrets: secrets, restic: restic, cacheDirectory: cacheDirectory)
        connection.shouldStop = stop.now
        guard var repository = try connection.repository(for: configuration) else { return nil }
        // For the short steps that finish the backup. All others use `stoppable`.
        repository.shouldStop = stop.afterGrace
        // Said explicitly, so that it is the folder whose free space we look at.
        repository.restic.environment["TMPDIR"] = temporaryFolder.path
        guard !repository.isReadOnly else { throw ReadOnlyDestination() }
        // Before anything else looks at the sources.
        try FolderCheck.run(
            configuration.sources, system: iCloud, limit: folderLimit, shouldStop: stop.now)
        var folder: String?
        if case .folder = configuration.destination {
            let path = String(repository.restic.repository.trimmingPrefix("local:"))
            try Self.refuseToBackUpItself(path, configuration)
            folder = path
        }
        var stoppable = repository
        stoppable.shouldStop = stop.now
        try stoppable.unlockStale()
        let (snapshots, areSomeUnreadable) = try stoppable.readableSnapshots()
        if areSomeUnreadable { status.suspectDamage(now: start) }
        let parent = Snapshot.parent(from: snapshots, host: configuration.host, now: start)

        var backup = try runRestic(
            repository, configuration, parent: parent, status: &status, progress: progress,
            stop: stop)
        switch backup.resticResult {
        case .failed(let reason):
            guard
                let full = FullDisk(
                    reason: reason, backupDisk: folder.flatMap(Volumes.space),
                    mac: Volumes.space(at: temporaryFolder.path))
            else { break }
            backup.resticResult = .failed(reason: full.explanation)
            backup.isBackupDiskFull = full.includesBackupDisk
        case .incomplete(let id, _), .complete(let id, _):
            // restic has been seen to report a snapshot that is not at the destination.
            try repository.confirm(snapshotID: id)
        }
        return backup
    }

    /// The sources and exclusions for this backup. They change with what is in `~/Library`.
    private func applyingSelection(
        of configuration: Configuration, stop: StopRequest
    ) throws -> Configuration {
        // Settings with fixed sources.
        if configuration.selection == nil { return configuration }
        let library = "\(home)/Library"
        // First, because nothing can end the listing below if the folder does not answer.
        try FolderCheck.run([library], system: iCloud, limit: folderLimit, shouldStop: stop.now)
        let names: [String]
        do {
            names = try DownloadPolicy.withoutDownloads {
                try FileManager.default.contentsOfDirectory(atPath: library)
            }
        } catch {
            throw UnreadableLibrary(path: library, reason: error.localizedDescription)
        }
        return try configuration.applyingSelection(home: home, library: names)
    }

    /// Labels the snapshot and tidies up if that is due, also if the backup disk was too full for a snapshot.
    /// The result is saved by now, so only damage changes the outcome. Other problems are noted, and what was
    /// stopped stays due.
    private func finish(
        _ backup: FinishedBackup, _ configuration: Configuration, status: inout Status,
        attempt: inout Status.Attempt, progress: ProgressReport, stop: StopRequest
    ) {
        var stoppable = backup.repository
        stoppable.shouldStop = stop.now
        switch backup.result {
        case .failed:
            guard backup.isBackupDiskFull else { return }
        case .complete(let id, _), .incomplete(let id, _):
            // Before the tidy-up, which can be cut short. It is quick, and stopping it could leave the
            // snapshot there twice, so it is not stopped at once. If it fails, the snapshot is kept for good.
            let label = Retention.label(for: backup.result, namesEveryGap: backup.namesEveryGap)
            if let label { _ = try? backup.repository.label(snapshotID: id, with: label) }
        }
        if status.isTidyUpDue(now: attempt.start) {
            tidyUp(
                stoppable, after: backup, configuration, status: &status, attempt: &attempt,
                progress: progress)
        } else if backup.isBackupDiskFull, status.damage == nil {
            // What the failed backup left behind would keep the disk full. This removes only data that no
            // snapshot uses, never a snapshot. If it fails as well, the reason we have is still the right one.
            progress.enter(.makingRoom)
            try? stoppable.prune()
        }
    }

    private func tidyUp(
        _ repository: Repository, after backup: FinishedBackup, _ configuration: Configuration,
        status: inout Status, attempt: inout Status.Attempt, progress: ProgressReport
    ) {
        progress.enter(.checking)
        let now = attempt.start
        var wasCheckClean = false
        do {
            try repository.tidyUp(
                newest: backup.time,
                part: configuration.destination.checkPart(cleanChecks: status.cleanChecks)
            ) {
                wasCheckClean = true
                status.recordCleanCheck()
                attempt.outcome = .init(backup.result, isDamaged: false)
                try save(status, with: attempt)
                progress.enter(.makingRoom)
            }
            status.tidyUpProblem = nil
        } catch RepositoryError.restic(.stopped, _), RepositoryError.restic(.locked, _) {
            // Locked means that something else uses the repository, such as a restore.
            return
        } catch RepositoryError.damaged(let detail) {
            status.damage = detail
            status.tidyUpProblem = nil
            attempt.outcome = .init(backup.result, isDamaged: true)
        } catch {
            status.tidyUpProblem = "\(error)"
        }
        status.planTidyUp(now: now, wasCheckClean: wasCheckClean)
    }

    /// Each run would save what the one before has added, until the disk is full.
    static func refuseToBackUpItself(
        _ repository: String, _ configuration: Configuration
    ) throws {
        let folder = URL(filePath: repository)
        // A source can contain the folder under both of these paths, but only if it is "/".
        for hidingDataVolume in [true, false] {
            let path = try Volumes.realPath(of: folder, hidingDataVolume: hidingDataVolume)
            let parts = path.unicodeScalars.split(separator: "/").map(String.init)
            for count in 0...parts.count {
                let outer = "/" + parts[..<count].joined(separator: "/")
                // Compares the folders themselves, because one folder can have several paths.
                for source in configuration.sources where try isSameItem(outer, source) {
                    // Exclusions are compared with the path that restic sees: the source as it is
                    // configured, and below it the names on the disk.
                    let inner = ([source == "/" ? "" : source] + parts[count...])
                        .joined(separator: "/")
                    guard configuration.exclusions.contains(where: { $0.matches(inner) }) else {
                        throw BackupInsideSource(source: source)
                    }
                }
            }
        }
    }

    private static func isSameItem(_ first: String, _ second: String) throws -> Bool {
        var (one, other) = (stat(), stat())
        guard stat(first, &one) == 0 else { throw POSIXFailure("stat") }
        // restic reports a source that cannot be found.
        guard stat(second, &other) == 0 else { return false }
        return one.st_dev == other.st_dev && one.st_ino == other.st_ino
    }

    // MARK: - Running restic

    private func runRestic(
        _ repository: Repository, _ configuration: Configuration, parent: Snapshot?,
        status: inout Status, progress: ProgressReport, stop: StopRequest
    ) throws -> FinishedBackup {
        let start = now()
        // What this scan cannot read, restic usually cannot read either, and reports it. In case it can
        // by then, folders with a problem are in `unnoticed`.
        let scan = try ICloudScan(
            sources: configuration.sources, exclusions: configuration.exclusions,
            change: parent.map {
                UnnoticedChange(parentStart: $0.time, parentEnd: $0.end, now: start)
            }, system: iCloud, limit: folderLimit, shouldStop: stop.now)
        // Must come after the scan and before restic starts, which inherits it.
        try DownloadPolicy.allowDownloads()

        var stoppable = repository
        stoppable.shouldStop = stop.now
        var usedParent = parent?.id
        var reducedParent: Snapshot?
        // If this fails, a later tidy-up removes it. Until then it does no harm.
        defer { if let reducedParent { try? repository.remove(reducedParents: [reducedParent]) } }
        if let parent, !scan.unnoticed.isEmpty {
            do {
                reducedParent = try stoppable.reduce(
                    parent: parent.id, without: scan.unnoticed, temporaryFolder: temporaryFolder)
                usedParent = reducedParent?.id
            } catch RepositoryError.restic(.other, let reason?)
                where FullDisk.isMentioned(in: reason)
            {
                return FinishedBackup(
                    repository: repository, time: start, resticResult: .failed(reason: reason))
            } catch RepositoryError.restic(.other, _), RepositoryError.unexpectedOutput {
                // Probably the parent is damaged. Without one, restic reads and downloads everything,
                // but misses nothing. It does not notice, though, if what it does not store again is
                // damaged.
                usedParent = nil
                status.suspectDamage(now: start)
            }
        }
        let (tooLarge, floor) = try planDownloads(
            scan, stoppable, parent: usedParent == nil ? nil : parent?.id, status: &status)

        let pass = BackupPass(
            repository: repository, configuration: configuration, scan: scan, start: start,
            tooLarge: tooLarge,
            evictions: EvictionQueue(scan: scan, eviction: eviction, shouldStop: stop.afterGrace),
            system: iCloud, floor: floor, freeSpace: freeSpace, temporaryFolder: temporaryFolder,
            onProgress: progress.count, shouldStop: stop.now)
        progress.enter(.backingUp)
        let outcome = try pass.run(parent: usedParent.map { .snapshot($0) } ?? .nothing)
        status.unexpectedOutput = outcome.unexpectedOutput
        if outcome.suggestsDamage { status.suspectDamage(now: start) }
        return FinishedBackup(
            repository: repository, time: start, resticResult: outcome.result,
            gaps: tooLarge + outcome.changed.map(FragileFile.inUse)
                + outcome.unknown.map(FragileFile.unknown), namesEveryGap: outcome.namesEveryGap)
    }

    /// Finds the iCloud-only files for which there is no space, and says how much space must stay free
    /// during the backup. That is nil if nothing will be downloaded.
    private func planDownloads(
        _ scan: ICloudScan, _ repository: Repository, parent: String?, status: inout Status
    ) throws -> (leftOut: [MissedItem], floor: Int64?) {
        if scan.files.isEmpty, scan.folders.isEmpty { return ([], nil) }
        let free = freeSpace()
        let floor = status.spaceFloor ?? BackupWatch.floor(freeSpace: free)
        if status.spaceFloor == nil {
            status.spaceFloor = floor
            // Now, so that it is also kept if this run is cut short.
            try store.write(status, to: FileName.status)
        }
        var plan = DownloadPlan(files: scan.files, freeSpace: free, floor: floor)
        let candidates = plan.filesToLookUp.map(\.path)
        if let parent, !candidates.isEmpty {
            plan.skipUnchanged(since: try repository.files(candidates, in: parent))
        }
        // If nothing will be downloaded, a nearly full Mac is no reason to stop. How much there is in
        // iCloud-only folders is unknown.
        let isDownloading = plan.hasDownloads || !scan.folders.isEmpty
        return (plan.leftOut, isDownloading ? floor : nil)
    }

    private static func measureFreeSpace() -> Int64 {
        let home = URL(filePath: NSHomeDirectory())
        let values = try? home.resourceValues(forKeys: [.volumeAvailableCapacityKey])
        // Not knowing is no reason to stop a backup.
        return values?.volumeAvailableCapacity.map(Int64.init) ?? .max
    }
}

/// Names of the files in our folder.
public enum FileName {
    /// The ``Configuration``.
    public static let config = "config.json"
    /// The ``Status``.
    public static let status = "status.json"
    /// The ``BackupProgress`` of a running backup.
    public static let progress = "progress.json"
}

/// The destination can be read but not changed.
public struct ReadOnlyDestination: Error, CustomStringConvertible {
    /// For the user.
    public var description: String {
        "Nothing can be saved to the backup disk, because macOS can only read it. It may be "
            + "write-protected or damaged."
    }
}

/// Without the names in `~/Library`, we do not know what to leave out.
struct UnreadableLibrary: Error, CustomStringConvertible {
    var path: String
    var reason: String

    /// For the user.
    var description: String {
        "Nothing was backed up, because Backfetch cannot look into “\(path)”: \(reason) Allow it in "
            + "System Settings under Privacy & Security, or restart the Mac."
    }
}

/// The backup would contain itself.
public struct BackupInsideSource: Error, Equatable, CustomStringConvertible {
    /// The source that contains it.
    public var source: String
    /// For the user.
    public var description: String {
        "The backup folder is inside “\(source)”, which is being backed up, so the backup would copy "
            + "itself every time. Choose another place for it, best on another disk."
    }
}

/// restic was not started, for a reason that is meant for the user as it is.
struct NotStarted: Error, CustomStringConvertible {
    var description: String
}

/// There is no configuration yet.
public struct NotSetUp: Error, CustomStringConvertible {
    /// For the user.
    public var description: String { "Backfetch is not set up yet." }
}
