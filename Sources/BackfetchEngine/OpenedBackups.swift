import BackfetchCore
import Foundation

/// Lists and restores the backups in one repository. Each call looks for the disk and opens the repository anew.
struct OpenedBackups: StoredBackups {
    /// How to get there, and with which keys.
    var connection: Connection
    /// See ``Repository/mayLock``.
    var mayLock: Bool
    /// Where the repository is, and its ID.
    var settings: @Sendable () throws -> Configuration

    func snapshots() async throws -> [Snapshot] {
        try await withRepository { repository in
            let (snapshots, areSomeUnreadable) = try repository.readableSnapshots()
            let ours = snapshots.filter(\.isOurs).sorted { $0.time > $1.time }
            // One damaged backup must not keep the user from restoring the others.
            if areSomeUnreadable { throw UnreadableBackups(others: ours) }
            return ours
        }
    }

    func files(in snapshotID: String, folder: String) async throws -> [BackedUpItem] {
        try await withRepository { try $0.files(in: snapshotID, folder: folder) }
    }

    func versions(
        of path: String, in snapshots: [Snapshot],
        onProgress: @escaping @Sendable (SearchProgress) -> Void
    ) async throws -> FileVersions {
        try await withRepository {
            try $0.versions(of: path, in: snapshots, onProgress: onProgress)
        }
    }

    func restore(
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
            do {
                let result = try Power.keepingAwake("Backfetch is restoring files") {
                    do {
                        return try repository.restore(paths, from: snapshotID, into: folder)
                    } catch RepositoryError.restic(.other, let reason?)
                        where repository.isOnDisk && FullDisk.hasStoppedLock(reason: reason)
                    {
                        return try restoreWithoutLock(
                            paths, from: snapshotID, into: folder, repository)
                    }
                }
                return result != .complete && isDiskGone() ? result.afterLosingTheDisk : result
            } catch RepositoryError.restic(.locked, _) {
                throw RestoreError.beingChecked
            }
        }
    }

    /// Whether the backups are on a disk that is not connected any more.
    private func isDiskGone() -> Bool {
        guard case .folder(let folder)? = try? settings().destination else { return false }
        return (try? Volumes.locate(folder)) == .notConnected
    }

    /// For a disk without space for a lock, after nothing was restored. The lock would keep a clean-up from removing what
    /// the restore still needs. Nobody can begin one there now, and later, when there is space again, our job cannot.
    private func restoreWithoutLock(
        _ paths: [String], from snapshotID: String, into folder: URL, _ repository: Repository
    ) throws -> RestoreResult {
        var repository = repository
        repository.mayLock = false
        do {
            return try BackupLock.withoutJob(in: connection.store) {
                try repository.restore(paths, from: snapshotID, into: folder)
            }
        } catch is BackupLock.Busy {
            throw RestoreError.backupRunning
        }
    }

    func withRepository<Result: Sendable>(
        _ body: @escaping @Sendable (Repository) throws -> Result
    ) async throws -> Result {
        try await onOwnThread { shouldStop in
            var connection = connection
            connection.shouldStop = shouldStop
            guard var repository = try connection.repository(for: settings()) else {
                throw DestinationNotConnected()
            }
            repository.shouldStop = shouldStop
            repository.mayLock = mayLock
            return try body(repository)
        }
    }
}
