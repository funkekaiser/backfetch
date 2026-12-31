import BackfetchCore
import Foundation

/// Does what ``DestinationBackend`` describes, on this Mac.
public struct LiveDestination: DestinationBackend {
    let backend: LiveBackend
    /// See ``DestinationBackend/id``.
    public let id: UUID

    private var saved: SavedSettings { backend.saved }
    /// Its folder, with the status and the lock. It may not be there yet.
    public var store: JSONStore { saved.store(of: id) }

    /// Adds a line about this destination to the log.
    public func note(_ event: LogEvent) {
        // Without the settings, only its ID is known.
        let destination = try? saved.current()?[id: id]?.destination
        backend.installation.log.write(event, for: LogLocation(id: id, destination))
    }

    // MARK: - Backups

    /// See ``DestinationBackend/situation()``.
    public func situation() async throws -> Situation {
        guard let settings = try saved.current(), let destination = settings[id: id] else {
            return .notSetUp
        }
        // Before the status, which the job saves before it lets go of the lock. The other way round, the end of
        // a backup in between would go unnoticed.
        var isRunning = try BackupLock.isHeld(in: store)
        if settings.isTurnedOff == true, !isRunning {
            return .turnedOff(try? store.read(Status.self, from: FileName.status) ?? Status())
        }
        let status: Status
        do {
            status = (try store.read(Status.self, from: FileName.status) ?? Status())
                .shown(addedOn: destination.added, now: .now)
        } catch let error as UnreadableFile {
            throw UnreadableStatus(reason: error.details ?? error.reason)
        }
        // It can also have begun just now.
        if !isRunning, status.hasTurnWithoutResult(now: .now) {
            isRunning = try BackupLock.isHeld(in: store)
        }
        guard isRunning else {
            return .idle(
                status.notingCutOff(now: .now).shown(withSizeLimit: destination.sizeLimit))
        }
        // It is only for showing, and gone at the end of a backup.
        let progress = try? store.read(BackupProgress.self, from: FileName.progress)
        return .running(progress, status)
    }

    /// See ``DestinationBackend/backUpNow()``.
    public func backUpNow() async throws {
        try await onOwnThread { _ in
            try SavedSettings.changing.withLock { _ in
                if try saved.listed(id).0.isTurnedOff == true { throw TurnedOff() }
                try startBackup()
            }
        }
    }

    /// Only for a destination in the list, and while nothing else changes that.
    func startBackup() throws {
        let store = try saved.createStore(of: id)
        if try BackupLock.isHeld(in: store) { return }
        try BackupRequest.make(in: store)
        do {
            // To install the job starts it too.
            if try !backend.launchJobs.repair(id, store: store) { try backend.launchJobs.start(id) }
        } catch {
            // Or a later start of the job would take an old wish for a new one.
            _ = try? BackupRequest.take(from: store)
            note(.jobNotSetUp(LogProblem(error)))
            throw error
        }
    }

    /// See ``DestinationBackend/stop()``.
    public func stop() async throws {
        try await onOwnThread { _ in try backend.launchJobs.stop(id) }
    }

    /// See ``DestinationBackend/repairBackgroundJob()``.
    public func repairBackgroundJob() async throws {
        try await onOwnThread { _ in
            try SavedSettings.changing.withLock { _ in
                guard let settings = try saved.current(), settings[id: id] != nil else { return }
                if settings.isTurnedOff == true { return try backend.launchJobs.remove(id) }
                do {
                    try backend.launchJobs.repair(id, store: store)
                } catch {
                    note(.jobNotSetUp(LogProblem(error)))
                    throw error
                }
            }
        }
    }

    // MARK: - Its settings and keys

    /// See ``DestinationBackend/setSizeLimit(_:)``.
    public func setSizeLimit(_ bytes: Int64) async throws {
        try await onOwnThread { _ in
            try saved.change { settings in
                guard let destination = settings[id: id] else { throw UnknownDestination() }
                guard !destination.destination.isDisk else { throw SetupProblem.diskNeedsNoLimit }
                settings.setSizeLimit(bytes, of: id)
            }
        }
    }

    /// See ``DestinationBackend/recoverySheet()``.
    public func recoverySheet() async throws -> RecoverySheet {
        let sheet = try await backend.setup.recoverySheet(for: saved.listed(id).1)
        backend.beginYear()
        return sheet
    }

    /// See ``DestinationBackend/enterKeyAgain(_:)``.
    public func enterKeyAgain(_ key: RecoveryKey) async throws {
        try await backend.setup.enterKeyAgain(key, for: id)
    }

    /// See ``DestinationBackend/changeLogin(to:key:)``.
    public func changeLogin(to login: NewLogin, key: RecoveryKey?) async throws {
        try await backend.setup.changeLogin(of: id, to: login, key: key)
    }

    // MARK: - Browsing

    /// See ``DestinationBackend/mountBackups()``.
    public func mountBackups() async throws -> any MountedBackups {
        let name = try saved.listed(id).1.name
        do {
            let backups = try backups()
            let repository = try await backups.withRepository { $0 }
            let volume = BackupVolume(
                repository: repository, place: name, parent: backend.volumes,
                isHidden: backend.hidesVolumes,
                renew: { old in
                    // As they are saved now, because the server can have another address meanwhile.
                    var backups = try self.backups()
                    backups.connection.shouldStop = old.shouldStop
                    return try backups.connection.repository(
                        for: backups.configuration, unlike: old)
                },
                status: { [store] in
                    // Without it, only less can be said about what is missing.
                    try? store.read(Status.self, from: FileName.status)
                })
            try await volume.start()
            return volume
        } catch {
            throw Self.browseProblem(error)
        }
    }

    /// With the words of restic and macOS only as details.
    static func browseProblem(_ error: any Error) -> any Error {
        switch error {
        case is MissingSecret, is KeychainFailure, RepositoryError.restic(.wrongPassword, _):
            return BrowseProblem(error, needsKeys: true)
        case let error as RepositoryError:
            return BrowseProblem(
                error, needsKeys: error.knownCause == .loginRefused,
                needsRepair: error.knownCause == .damagedData)
        case let damage as UnreadableBackups:
            return BrowseProblem(
                "\(damage) The repair guide says what you can still try.", needsRepair: true)
        case let error as VolumeError:
            return BrowseProblem(error)
        case let failure as POSIXFailure:
            return BrowseProblem(VolumeError.notMounted(failure.words))
        default:
            return error
        }
    }

    // MARK: - Restoring

    /// See ``StoredBackups/snapshots()``.
    public func snapshots() async throws -> [Snapshot] { try await backups().snapshots() }

    /// See ``StoredBackups/files(in:folder:)``.
    public func files(in snapshotID: String, folder: String) async throws -> [BackedUpItem] {
        try await backups().files(in: snapshotID, folder: folder)
    }

    /// See ``StoredBackups/versions(of:in:onProgress:)``.
    public func versions(
        of path: String, in snapshots: [Snapshot],
        onProgress: @escaping @Sendable (SearchProgress) -> Void
    ) async throws -> FileVersions {
        try await backups().versions(of: path, in: snapshots, onProgress: onProgress)
    }

    /// See ``StoredBackups/restore(_:from:into:onProgress:)``.
    public func restore(
        _ paths: [String], from snapshotID: String, into folder: URL,
        onProgress: @escaping @Sendable (RestoreProgress) -> Void
    ) async throws -> RestoreResult {
        try await backups().restore(
            paths, from: snapshotID, into: folder, onProgress: onProgress)
    }

    private func backups() throws -> OpenedBackups {
        // First, so that no folder is made for one that is not in the list.
        let (settings, destination) = try saved.listed(id)
        return OpenedBackups(
            connection: try backend.installation.connection(to: id),
            mayLock: true, configuration: settings.configuration(for: destination))
    }
}
