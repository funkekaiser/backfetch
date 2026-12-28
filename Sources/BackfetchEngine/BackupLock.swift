import Foundation

/// Makes sure that two backups never run at the same time.
public enum BackupLock {
    /// Another backup is running.
    public struct Busy: Error, CustomStringConvertible {
        /// For the user.
        public var description: String { "Another backup is already running." }
    }

    static let lockFile = "backup.lock"

    /// Runs `body` while holding the lock, or throws ``Busy`` at once if another backup has it.
    ///
    /// The system releases the lock when this process ends, however it ends.
    public static func run<T>(in store: JSONStore, _ body: () throws -> T) throws -> T {
        // The file is never deleted. Otherwise two processes could lock two different files of the
        // same name. A child such as ssh must not inherit the lock, or it would keep it after we
        // were killed.
        let path = store.folder.appending(path: lockFile).path
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXFailure("open") }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { throw Busy() }
            throw POSIXFailure("flock")
        }
        // Closing alone is not enough: a process that is just being started somewhere else in the
        // program has a copy of the descriptor for a moment, and with it the lock.
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }
}
