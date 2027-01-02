import BackfetchCore
import Darwin
import Foundation

/// One backup from start to end. This is what the background job runs.
public struct BackupJob: Sendable {
    /// What it works with.
    public var installation: Installation
    /// The destination in the list to which the backup goes.
    public var id: UUID

    var iCloud = FileSystem.real
    var eviction = Eviction()
    /// Bytes free on this Mac.
    var freeSpace: @Sendable () -> Int64 = {
        // Not knowing is no reason to stop a backup.
        Volumes.space(at: NSHomeDirectory())?.free ?? .max
    }
    /// The space on the disk with this folder, or nil if it cannot be measured.
    var diskSpace: @Sendable (String) -> FullDisk.Space? = Volumes.space
    /// Where restic puts temporary files.
    var temporaryFolder = FileManager.default.temporaryDirectory
    /// How many seconds a folder may take to answer.
    var folderLimit: TimeInterval = 60
    /// How many seconds longer than all others the short steps that finish a backup may take after a stop.
    /// Together with ending restic, it has to stay well below the 60 seconds after which macOS kills us.
    var stopGrace: TimeInterval = 20
    /// How often it lets the same other backup go first, about twice a second.
    var patience = WaitingLine.patience
    /// The clock.
    var now: @Sendable () -> Date = { .now }

    /// Creates a job. Nothing is started yet.
    public init(installation: Installation, id: UUID) {
        self.installation = installation
        self.id = id
    }

    private var saved: SavedSettings { installation.saved }
    private var store: JSONStore { saved.store(of: id) }

    /// Waits for its turn, makes a backup, now and then tidies up, and saves the status. Blocks the calling thread.
    ///
    /// Throws only if no attempt was made or its result could not be saved: when another job for this destination is
    /// there, or when our own files cannot be read or written. Everything else is an outcome.
    ///
    /// - Parameters:
    ///   - onProgress: gets each new phase and restic's counters. Never called twice at the same time.
    ///   - shouldStop: asked about once a second, from several threads. A returned reason stops the backup,
    ///     which has then failed. While it waits for its turn, that is no attempt, so the status stays as it was. Once
    ///     there is a snapshot, it only stops the tidy-up, unless the destination no longer answers.
    ///   - isOnHotspot: whether this Mac is online only through a hotspot. Then a backup to a server or cloud storage does
    ///     not begin, or stops, and is not a failure. Asked like `shouldStop`. Nil if the user has asked for the backup,
    ///     who gets it with any connection.
    public func run(
        onProgress: @escaping @Sendable (BackupProgress) -> Void = { _ in },
        shouldStop: @escaping @Sendable () -> String? = { nil },
        isOnHotspot: (@Sendable () -> Bool)? = nil
    ) throws -> Status {
        let asked = now()
        let stop = StopRequest(grace: stopGrace, shouldStop)
        // First, so that no folder is made for a destination that is not in the list.
        _ = try configuration()
        return try BackupLock.run(in: saved.createStore(of: id)) {
            let progress = ProgressReport(store: store, onProgress: onProgress)
            defer { progress.end() }
            // It can have been removed a moment ago.
            let destination = try configuration().destination
            // Without waiting for a turn, because there is nothing to do in it.
            if let status = try waiting(at: destination, asked: asked, isOnHotspot) {
                return status
            }
            var line = WaitingLine(saved: saved, id: id, patience: patience)
            let status = try BackupLock.inTurn(
                in: installation.root, onWait: { progress.enter(.waiting) }, shouldStop: stop.now,
                givesWay: { line.givesWay(now: now()) }
            ) {
                progress.enter(.preparing)
                return try takeTurn(
                    asked: asked, progress: progress, stop: stop, isOnHotspot: isOnHotspot)
            }
            return try status ?? readStatus(now: now())
        }
    }

    /// Takes note of it if the destination is away or not to be used now. Otherwise nil.
    private func waiting(
        at destination: Destination, asked: Date, _ isOnHotspot: (@Sendable () -> Bool)?
    ) throws -> Status? {
        let outcome: Status.Outcome
        switch destination {
        case .folder(let folder):
            guard case .notConnected? = try? Volumes.locate(folder) else { return nil }
            outcome = .waitingForDisk
        case .sftp, .s3:
            guard isOnHotspot?() == true else { return nil }
            outcome = .waitingForWiFi
        }
        let time = now()
        note(.backupEnded(.init(outcome)), destination)
        return try save(
            readStatus(now: time),
            with: .init(asked: asked, start: time, end: time, outcome: outcome))
    }

    private func note(_ event: LogEvent, _ destination: Destination) {
        installation.log.write(event, for: LogLocation(id: id, destination), at: now())
    }

    /// Runs a part of the clean-up, and notes how it ended.
    private func noting(
        _ end: (LogProblem?) -> LogEvent, _ destination: Destination, _ part: () throws -> Void
    ) throws {
        do {
            try part()
        } catch {
            note(end(Self.problem(error, at: destination)), destination)
            throw error
        }
        note(end(nil), destination)
    }

    /// Why a backup stops when the connection becomes a hotspot. Never shown.
    private static let hotspot = "It waits for Wi-Fi."

    /// Whether something did not work only because the connection has become a hotspot. The change can also break the
    /// connection before restic is stopped, and there are many words for that. A cause that is known for sure is a real
    /// one. Whatever else it was, the next try on Wi-Fi shows it.
    private static func isHotspot(_ why: Explanation, _ stop: StopRequest) -> Bool {
        guard stop.now() == hotspot else { return false }
        if why.words == hotspot { return true }
        guard let details = why.details else { return false }
        return [nil, .noConnection, .noSession].contains(KnownCause(in: details))
    }

    /// As the settings are now. The user can have changed them during the wait.
    private func configuration() throws -> Configuration {
        let (settings, destination) = try saved.listed(id)
        // In case launchd still has the job.
        if settings.isTurnedOff == true { throw TurnedOff() }
        return settings.configuration(for: destination)
    }

    /// The backup and everything that belongs to it. No other backup runs meanwhile.
    private func takeTurn(
        asked: Date, progress: ProgressReport, stop: StopRequest,
        isOnHotspot: (@Sendable () -> Bool)?
    ) throws -> Status {
        let configuration = try configuration()
        // The connection can have changed during the wait.
        if let status = try waiting(at: configuration.destination, asked: asked, isOnHotspot) {
            return status
        }
        var stop = stop
        if let isOnHotspot, !configuration.destination.isDisk {
            stop = StopRequest(grace: stopGrace) { [stop] in
                stop.now() ?? (isOnHotspot() ? Self.hotspot : nil)
            }
        }
        // Only now, because files can change during the wait.
        let start = now()
        var status = try readStatus(now: start)
        status.beginTurn(at: start)
        // If that fails, for example because this Mac is full, it is no reason to do without a backup.
        try? store.write(status, to: FileName.status)
        note(
            .backupStarted(isRequested: isOnHotspot == nil, installation.versions),
            configuration.destination)

        let backup: FinishedBackup?
        var problem: LogProblem?
        var attempt = Status.Attempt(
            asked: asked, start: start, end: start, outcome: .waitingForDisk)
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
            attempt.outcome = Self.failure(Explanation(error))
            problem = LogProblem(error)
        }
        if case .failed(let reason, let details) = attempt.outcome {
            if let stopReason = stop.now() {
                // It can also have failed for another reason just before the stop.
                if Self.isHotspot(Explanation(reason, details: details), stop) {
                    attempt.outcome = .waitingForWiFi
                } else if reason == stopReason {
                    attempt.outcome = .stopped
                }
            } else {
                let why = Self.explanation(
                    Explanation(reason, details: details), at: configuration.destination)
                if why.words == Self.diskDisconnected { problem = .diskDisconnected }
                attempt.outcome = Self.failure(why)
            }
        }
        attempt.end = now()
        note(
            .backupEnded(
                .init(attempt.outcome, isDamaged: status.damage != nil, problem: problem)),
            configuration.destination)
        // Now, because the tidy-up can take hours, and this run could be cut short in it. If that fails, the snapshot
        // still needs its label, and the last save reports the problem.
        _ = try? save(status, with: attempt)
        if case .failed(_, let details?) = attempt.outcome,
            KnownCause(in: details) == .damagedData
        {
            lookForDamage(
                configuration, status: &status, now: start, progress: progress, stop: stop)
        } else if let backup {
            finish(
                backup, configuration, status: &status, attempt: &attempt, progress: progress,
                stop: stop)
        }
        return try save(status, with: attempt)
    }

    private static let diskDisconnected =
        "The backup disk was disconnected before Backfetch was finished. The backups made before are still there. "
        + "Connect it again, and the next backup starts by itself.\n\nIf you did not disconnect it, check the "
        + "cable."

    /// The reason for the user. If the disk was pulled out, that is the reason, and restic only complains about
    /// some file on it.
    private static func explanation(
        _ reason: Explanation, at destination: Destination
    ) -> Explanation {
        guard case .folder(let folder) = destination,
            case .notConnected? = try? Volumes.locate(folder)
        else { return reason }
        return Explanation(diskDisconnected, details: reason.full)
    }

    /// What the log says about a part of the clean-up. As for the user, a disk that was pulled out is the reason, unless
    /// the error is a clear one.
    private static func problem(_ error: any Error, at destination: Destination) -> LogProblem {
        let problem = LogProblem(error)
        switch problem {
        case .restic(.stopped), .damaged, .suspectedDamage, .spaceDidNotAppear: return problem
        default:
            let why = explanation(Explanation(error), at: destination)
            return why.words == diskDisconnected ? .diskDisconnected : problem
        }
    }

    private static func failure(_ why: Explanation) -> Status.Outcome {
        .failed(reason: why.words, details: why.details)
    }

    /// Only for the start of an attempt, because it takes note of a backup before that was cut off.
    ///
    /// If the file cannot be used, it is kept under another name, and we begin with an empty status, or there
    /// would never be a backup again. The tidy-up is then due, so the repository is checked at once. Known
    /// damage is taken over if at least that can be read, as in a status from another version.
    private func readStatus(now: Date) throws -> Status {
        do {
            return (try store.read(Status.self, from: FileName.status) ?? Status())
                .notingCutOff(now: now)
        } catch is UnreadableFile {
            let record = try? store.read(Status.CheckRecord.self, from: FileName.status)
            var status = record.map(Status.init) ?? Status()
            // It may have said that a check is needed.
            status.requireCheck()
            try store.keepCopy(of: FileName.status, now: now)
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
        /// files that were in use.
        var gaps: [MissedItem] = []
        /// The backup folder, or nil for a server.
        var folder: String?
        /// If the backup disk is full, how many bytes have to be free before the next try.
        var mustBeFree: Int64?
        /// Whether there was a sign that stored data is damaged. Only a check can tell.
        var suggestsDamage = false

        var result: BackupResult { resticResult.withGaps(gaps) }
    }

    /// Returns nil if the backup disk is not connected.
    private func backUp(
        _ configuration: Configuration, start: Date, status: inout Status,
        progress: ProgressReport, stop: StopRequest
    ) throws -> FinishedBackup? {
        let configuration = try applyingSelection(of: configuration, stop: stop)
        try configuration.validate()
        var connection = try installation.connection(to: id)
        connection.shouldStop = stop.now
        guard var repository = try connection.repository(for: configuration) else { return nil }
        repository.restic.timeToStop = stop.timeLeft
        // For the short steps that finish the backup. All others use `stoppable`.
        repository.shouldStop = stop.afterGrace
        // Said explicitly, so that it is the folder whose free space we look at.
        repository.restic.environment["TMPDIR"] = temporaryFolder.path
        if let code = repository.writeRefusal {
            throw ReadOnlyDestination(isForbidden: code == EACCES)
        }
        let folder = repository.folder
        var stoppable = repository
        stoppable.shouldStop = stop.now
        try stoppable.unlockStale()
        let (snapshots, unreadable) = try stoppable.readableSnapshots()
        let parent = Snapshot.parent(from: snapshots, host: configuration.host, now: start)

        // The real time, because it is compared with the dates of files.
        let realStart = Date.now
        let backupDisk = { @Sendable [diskSpace] in folder.flatMap(diskSpace) }
        var backup =
            if backupDisk()?.isBelowMargin == true {
                FinishedBackup(
                    repository: repository, time: start,
                    resticResult: .failed(reason: FullDisk.backupDisk.explanation))
            } else {
                try runRestic(
                    repository, configuration, parent: parent, backupDisk: backupDisk,
                    progress: progress, stop: stop)
            }
        backup.folder = folder
        if !unreadable.isEmpty { backup.suggestsDamage = true }
        if backup.suggestsDamage { status.suspectDamage(now: start) }
        switch backup.resticResult {
        case .failed(let reason, let details):
            let space = backupDisk()
            guard stop.now() == nil,
                let full = FullDisk(
                    reason: details ?? reason, backupDisk: space,
                    mac: diskSpace(temporaryFolder.path))
            else { break }
            backup.resticResult = .failed(reason: full.explanation, details: details)
            if full == .backupDisk, let folder, let space {
                backup.mustBeFree = space.goal(
                    afterWriting: Volumes.bytesWritten(to: folder + "/data", since: realStart))
            }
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
        let names = try Library.names(
            home: installation.home, system: iCloud, limit: folderLimit, shouldStop: stop.now)
        return try configuration.applyingSelection(home: installation.home, library: names)
    }

    /// Labels the snapshot and tidies up if that is due, also if the backup disk was too full for a snapshot.
    /// The result is saved by now, so only damage changes the outcome. Other problems are noted.
    private func finish(
        _ backup: FinishedBackup, _ configuration: Configuration, status: inout Status,
        attempt: inout Status.Attempt, progress: ProgressReport, stop: StopRequest
    ) {
        var stoppable = backup.repository
        stoppable.shouldStop = stop.now
        // The label comes before the tidy-up, which can be cut short. It is quick, and stopping it could leave
        // the snapshot there twice, so it is not stopped at once. If it fails, the snapshot is kept for good.
        switch backup.result {
        case .failed:
            guard backup.mustBeFree != nil else { return }
        case .complete(let id, _):
            _ = try? backup.repository.label(snapshotID: id, with: Retention.complete)
        case .incomplete(let id, _):
            _ = try? backup.repository.label(snapshotID: id, with: Retention.incomplete)
        }
        // Nothing is begun after a stop, so it is still due with the next backup.
        if let reason = stop.now() {
            if reason == Self.hotspot { status.recordTidyUpCutOffByHotspot(now: attempt.start) }
            return
        }
        // If the size cannot be found out, the weekly tidy-up tries it again and reports that.
        let missing = { try missingSpace(in: stoppable, after: backup, configuration) }
        if status.isTidyUpShortOfSpace, backup.mustBeFree == nil, let bytes = try? missing(),
            bytes <= 0
        {
            // For example because the user has deleted files. Otherwise the warning would stay until the next turn.
            status.recordEnoughSpace()
        }
        if status.isTidyUpDue(
            now: attempt.start, sizeLimit: configuration.sizeLimit,
            isSpaceShort: ((try? missing()) ?? 0) > 0)
        {
            tidyUp(
                stoppable, after: backup, configuration, missing: missing, status: &status,
                attempt: &attempt, progress: progress, stop: stop)
        } else if backup.mustBeFree != nil, status.damage == nil, !backup.suggestsDamage {
            // What failed backups have written could be all that fills the disk, and block every backup until the
            // next tidy-up. No backup is removed. If it fails, the next one tries again.
            progress.enter(.makingRoom)
            note(.cleanUpStarted, configuration.destination)
            try? noting(LogEvent.cleanUpEnded, configuration.destination) {
                try stoppable.prune(
                    freeSpace: { backup.folder.flatMap(diskSpace)?.free }, isSpaceShort: false)
            }
        }
    }

    /// Checks at once, but at most once a day, after a backup that failed because of a sign of damage. Otherwise damage
    /// that stops every backup would never be confirmed, because the usual check comes after a backup. Removes nothing.
    private func lookForDamage(
        _ configuration: Configuration, status: inout Status, now: Date, progress: ProgressReport,
        stop: StopRequest
    ) {
        status.suspectDamage(now: now)
        guard stop.now() == nil, status.isTidyUpDue(now: now) else { return }
        progress.enter(.checking)
        do {
            let connection = try installation.connection(to: id)
            guard
                var repository = try connection.unopenedRepository(at: configuration.destination)
            else { return }
            repository.restic.timeToStop = stop.timeLeft
            repository.restic.environment["TMPDIR"] = temporaryFolder.path
            repository.shouldStop = stop.now
            note(.checkStarted, configuration.destination)
            try noting(LogEvent.checkEnded, configuration.destination) { try repository.check() }
            // Nothing has compared it yet.
            if try repository.open() == configuration.repositoryID { status.recordCleanCheck() }
            status.postponeTidyUp(now: now)
        } catch RepositoryError.damaged(let detail) {
            status.damage = detail
            status.planTidyUp(now: now, inDays: 1)
        } catch RepositoryError.restic(.stopped, _), RepositoryError.suspectedDamage {
            // Still due, and the failed backup says already that something is wrong.
        } catch {
            // The failed backup says already that something is wrong.
            status.postponeTidyUp(now: now)
        }
    }

    /// How many bytes have to be freed, on a full backup disk or because of the size limit.
    private func missingSpace(
        in repository: Repository, after backup: FinishedBackup, _ configuration: Configuration
    ) throws -> Int64 {
        if let mustBeFree = backup.mustBeFree {
            // If the disk is gone by now, nothing can be removed from it.
            return backup.folder.flatMap(diskSpace).map { mustBeFree - $0.free } ?? 0
        }
        if configuration.sizeLimit == nil { return 0 }
        return configuration.excess(of: try repository.size(of: repository.snapshots()))
    }

    private func tidyUp(
        _ repository: Repository, after backup: FinishedBackup, _ configuration: Configuration,
        missing: () throws -> Int64, status: inout Status, attempt: inout Status.Attempt,
        progress: ProgressReport, stop: StopRequest
    ) {
        progress.enter(.checking)
        let now = attempt.start
        let destination = configuration.destination
        note(.checkStarted, destination)
        var isChecked = false
        // The clean-up only begins after a clean check.
        let end = { isChecked ? LogEvent.cleanUpEnded($0) : .checkEnded($0) }
        do {
            try noting(end, destination) {
                try repository.tidyUp(
                    newest: backup.time,
                    freeSpace: { backup.folder.flatMap(diskSpace)?.free }, missing: missing,
                    onCleanCheck: {
                        isChecked = true
                        note(.checkEnded(nil), destination)
                        note(.cleanUpStarted, destination)
                        status.recordCleanCheck()
                        attempt.outcome = .init(backup.result, isDamaged: false)
                        try save(status, with: attempt)
                        progress.enter(.makingRoom)
                    })
            }
            status.planTidyUp(now: now, inDays: 7)
        } catch RepositoryError.suspectedDamage(let detail) {
            // Whoever has stopped it: it is told at once, and tried again with the next backup.
            status.planTidyUp(
                now: now, problem: Explanation(RepositoryError.suspectedDamage(detail)),
                kind: .suspectedDamage, inDays: 0)
        } catch RepositoryError.restic(.stopped, reason: Self.hotspot) {
            status.recordTidyUpCutOffByHotspot(now: now)
        } catch RepositoryError.restic(.stopped, _) {
            status.recordStoppedTidyUp(
                now: now, isDamageSuspected: backup.suggestsDamage,
                sizeLimit: configuration.sizeLimit)
        } catch RepositoryError.damaged(let detail) {
            status.damage = detail
            status.planTidyUp(now: now, inDays: 1)
            attempt.outcome = .init(backup.result, isDamaged: true)
        } catch let error as RepositoryError where error == .spaceDidNotAppear {
            // Tomorrow it would remove more backups for nothing.
            status.planTidyUp(now: now, problem: Explanation(error), inDays: 7)
        } catch  where Self.isHotspot(Explanation(error), stop) {
            status.recordTidyUpCutOffByHotspot(now: now)
        } catch {
            var why = Self.explanation(Explanation(error), at: configuration.destination)
            var days = 1.0
            var kind: Status.TidyUpProblemKind?
            if let error = error as? RepositoryError,
                [.tooLittleSpace, .noCompleteBackup].contains(error)
            {
                kind = .space
            }
            if case RepositoryError.restic(.other, let reason?) = error,
                let full = FullDisk.stoppingCleanUp(
                    reason: reason, folder: backup.folder,
                    backupDisk: backup.folder.flatMap(diskSpace),
                    mac: diskSpace(temporaryFolder.path))
            {
                why.words =
                    isChecked ? full.unfinishedCleanUpExplanation : full.cleanUpExplanation
                if full == .backupDisk { kind = .space }
                // It took no time, and works as soon as somebody has made a little space.
                if !isChecked { days = 0 }
                // Or that would promise to make room.
                if case .failed = backup.result { attempt.outcome = Self.failure(why) }
            }
            status.planTidyUp(
                now: now, problem: why, kind: kind, inDays: days, sizeLimit: configuration.sizeLimit
            )
        }
    }

    // MARK: - Running restic

    private func runRestic(
        _ repository: Repository, _ configuration: Configuration, parent: Snapshot?,
        backupDisk: @escaping @Sendable () -> FullDisk.Space?, progress: ProgressReport,
        stop: StopRequest
    ) throws -> FinishedBackup {
        let start = now()
        // What this scan cannot read, restic usually cannot read either, and reports it. In case it can
        // by then, folders with a problem are in `unnoticed`.
        let scan = try ICloudScan(
            sources: configuration.sources, exclusions: configuration.exclusions,
            change: parent.map {
                UnnoticedChange(parentStart: $0.time, parentEnd: $0.end)
            }, system: iCloud, limit: folderLimit, shouldStop: stop.now)
        // Must come after the scan and before restic starts, which inherits it.
        try DownloadPolicy.allowDownloads()

        var stoppable = repository
        stoppable.shouldStop = stop.now
        var usedParent = parent?.id
        var suggestsDamage = false
        var reducedParent: Snapshot?
        // If this fails, a later tidy-up removes it. Until then it does no harm.
        defer { if let reducedParent { try? repository.remove(reducedParents: [reducedParent]) } }
        if let parent, !scan.unnoticed.isEmpty {
            do {
                reducedParent = try stoppable.reduce(
                    parent: parent.id, without: scan.unnoticed, temporaryFolder: temporaryFolder)
                usedParent = reducedParent?.id
            } catch RepositoryError.restic(.other, let reason?)
                where FullDisk(
                    reason: reason, backupDisk: backupDisk(), mac: diskSpace(temporaryFolder.path))
                != nil
            {
                return FinishedBackup(
                    repository: repository, time: start,
                    resticResult: .failed(reason: reason, details: reason))
            } catch RepositoryError.restic(.other, _), RepositoryError.unexpectedOutput {
                // Probably the parent is damaged. Without one, restic reads and downloads everything,
                // but misses nothing. It does not notice, though, if what it does not store again is
                // damaged.
                usedParent = nil
                suggestsDamage = true
            }
        }
        let (tooLarge, isDownloading) = try planDownloads(
            scan, stoppable, parent: usedParent == nil ? nil : parent?.id)

        let pass = BackupPass(
            restic: repository.restic, configuration: configuration, scan: scan, start: start,
            tooLarge: tooLarge,
            evictions: EvictionQueue(scan: scan, eviction: eviction, shouldStop: stop.afterGrace),
            system: iCloud, isDownloading: isDownloading, freeSpace: freeSpace,
            backupDisk: backupDisk, temporaryFolder: temporaryFolder,
            onProgress: progress.count, shouldStop: stop.now)
        progress.enter(.backingUp)
        let outcome = try pass.run(parent: usedParent.map { .snapshot($0) } ?? .nothing)
        return FinishedBackup(
            repository: repository, time: start, resticResult: outcome.result,
            gaps: tooLarge + outcome.inUse.map(FragileFile.inUse),
            suggestsDamage: suggestsDamage || outcome.suggestsDamage)
    }

    /// Finds the iCloud-only files for which there is no space, and says whether anything else may be
    /// downloaded.
    private func planDownloads(
        _ scan: ICloudScan, _ repository: Repository, parent: String?
    ) throws -> (leftOut: [MissedItem], isDownloading: Bool) {
        var plan = DownloadPlan(
            files: scan.files, freeSpace: freeSpace())
        let candidates = plan.filesToLookUp.map(\.path)
        if let parent, !candidates.isEmpty {
            plan.skipUnchanged(since: try repository.files(candidates, in: parent))
        }
        // If nothing will be downloaded, a nearly full Mac is no reason to stop. How much there is in
        // iCloud-only folders is unknown.
        return (plan.leftOut, plan.hasDownloads || !scan.folders.isEmpty)
    }
}
