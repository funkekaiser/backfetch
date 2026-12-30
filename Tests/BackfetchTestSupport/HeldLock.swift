import BackfetchEngine
import Foundation

extension BackupLock {
    /// Runs `body` while the lock of a destination is held, as during a backup of another program.
    @discardableResult
    package static func held<Result>(
        in store: JSONStore, isolation: isolated (any Actor)? = #isolation,
        _ body: () async throws -> Result
    ) async throws -> Result {
        let descriptor = open(
            store.folder.appending(path: lockFile).path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        // Closing alone is not enough: a program that is just being started somewhere else has a copy of the
        // descriptor for a moment.
        defer { flock(descriptor, LOCK_UN) }
        return try await body()
    }
}
