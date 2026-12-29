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
                return try Power.keepingAwake("Backfetch is restoring files") {
                    try repository.restore(paths, from: snapshotID, into: folder)
                }
            } catch RepositoryError.restic(.locked, _) {
                throw RestoreError.beingChecked
            }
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
