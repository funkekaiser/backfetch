import BackfetchCore
import Foundation

/// Does what ``Backend`` describes, on this Mac: backups, settings and restoring.
public struct LiveBackend: Sendable {
    /// Our folder with the configuration, the status and the lock.
    public var store: JSONStore
    /// Where the recovery key and the storage keys are.
    public var secrets: any SecretStore
    /// The restic program.
    public var restic: URL
    /// restic's cache.
    public var cacheDirectory: URL
    /// Starts and stops the backups.
    public var launchJob: LaunchJob

    /// Creates a value. Nothing is started yet.
    public init(
        store: JSONStore, secrets: any SecretStore, restic: URL, cacheDirectory: URL,
        launchJob: LaunchJob
    ) {
        self.store = store
        self.secrets = secrets
        self.restic = restic
        self.cacheDirectory = cacheDirectory
        self.launchJob = launchJob
    }

    // MARK: - Backups

    /// See ``Backend/situation()``.
    public func situation() async throws -> Situation {
        guard try await settings() != nil else { return .notSetUp }
        // Before the status, which the job saves before it lets go of the lock. The other way round, the end of
        // a backup in between would go unnoticed.
        let isRunning = try BackupLock.isHeld(in: store)
        let status = try store.read(Status.self, from: FileName.status) ?? Status()
        guard isRunning else { return .idle(status) }
        // It is only for showing, and gone at the end of a backup.
        let progress = try? store.read(BackupProgress.self, from: FileName.progress)
        return .running(progress, status)
    }

    /// See ``Backend/backUpNow()``.
    public func backUpNow() async throws {
        try await onOwnThread { _ in
            guard try store.read(Configuration.self, from: FileName.config) != nil else {
                throw NotSetUp()
            }
            if try BackupLock.isHeld(in: store) { return }
            try BackupRequest.make(in: store)
            do {
                // To install the job starts it too.
                if try !launchJob.repair(store: store) { try launchJob.start() }
            } catch {
                // Or a later start of the job would take an old wish for a new one.
                _ = try? BackupRequest.take(from: store)
                throw error
            }
        }
    }

    /// See ``Backend/stop()``.
    public func stop() async throws {
        try await onOwnThread { _ in try launchJob.stop() }
    }

    // MARK: - Settings

    /// See ``Backend/settings()``.
    public func settings() async throws -> Configuration? {
        try store.read(Configuration.self, from: FileName.config)
    }

    /// See ``Backend/change(_:)``.
    public func change(_ selection: Selection) async throws {
        guard let old = try await settings() else { throw NotSetUp() }
        try store.write(
            Configuration(
                destination: old.destination, repositoryID: old.repositoryID, host: old.host,
                selection: selection), to: FileName.config)
    }

    // MARK: - Restoring

    /// See ``Backend/snapshots()``.
    public func snapshots() async throws -> [Snapshot] {
        try await withRepository { repository in
            try repository.snapshots().filter(\.isOurs).sorted { $0.time > $1.time }
        }
    }

    /// See ``Backend/files(in:folder:)``.
    public func files(in snapshotID: String, folder: String) async throws -> [BackedUpItem] {
        try await withRepository { try $0.files(in: snapshotID, folder: folder) }
    }

    /// See ``Backend/versions(of:)``.
    public func versions(of path: String) async throws -> [FileVersion] {
        try await withRepository { try $0.versions(of: path) }
    }

    /// See ``Backend/restore(_:from:into:onProgress:)``.
    public func restore(
        _ paths: [String], from snapshotID: String, into folder: URL,
        onProgress: @escaping @Sendable (RestoreProgress) -> Void
    ) async throws -> RestoreResult {
        try await withRepository { repository in
            var repository = repository
            // Once a second is enough. By default it is more often.
            repository.restic.environment["RESTIC_PROGRESS_FPS"] = "1"
            repository.restic.onOutput = { line in
                if let progress = RestoreProgress(line: line) { onProgress(progress) }
            }
            return try repository.restore(paths, from: snapshotID, into: folder)
        }
    }

    private func withRepository<Result: Sendable>(
        _ body: @escaping @Sendable (Repository) throws -> Result
    ) async throws -> Result {
        try await onOwnThread { shouldStop in
            guard let configuration = try store.read(Configuration.self, from: FileName.config)
            else { throw NotSetUp() }
            var connection = Connection(
                store: store, secrets: secrets, restic: restic, cacheDirectory: cacheDirectory)
            connection.shouldStop = shouldStop
            guard var repository = try connection.repository(for: configuration) else {
                throw DestinationNotConnected()
            }
            repository.shouldStop = shouldStop
            return try body(repository)
        }
    }
}
