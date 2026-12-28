import Foundation

/// Makes sure that two backups never run at the same time, and notices
/// when an earlier run was cut short.
public enum BackupLock {
    /// Another backup is running.
    public struct Busy: Error, CustomStringConvertible {
        /// For the user.
        public var description: String {
            "Another backup is already running. Stop it, or try again when it has ended."
        }
    }

    /// Kept in a file while a backup runs.
    public struct RunningRecord: Codable, Equatable, Sendable {
        /// When the run started, or nil if the record is damaged.
        public var start: Date?
    }

    static let lockFile = "backup.lock"
    static let recordFile = "running.json"

    /// Runs `body` while holding the lock, or throws ``Busy`` at once if another backup has it.
    ///
    /// The system releases the lock when this process ends, however it ends. The record then stays
    /// behind, and the next run gets it as `interrupted`.
    public static func run<T>(
        in store: JSONStore, now: Date, _ body: (_ interrupted: RunningRecord?) throws -> T
    ) throws -> T {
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

        let interrupted: RunningRecord?
        do {
            interrupted = try store.read(RunningRecord.self, from: recordFile)
        } catch is UnreadableFile {
            // That it is there says enough. As an error it would stop this and all later backups.
            interrupted = RunningRecord(start: nil)
        }
        try store.write(RunningRecord(start: now), to: recordFile)
        // Runs before the lock is released. If it fails, the next run wrongly believes that this
        // one was cut short, which is no reason to lose the result of a backup.
        defer { try? store.remove(recordFile) }
        return try body(interrupted)
    }

    /// Whether a backup is running. Only asks and never takes the lock, not even for a moment: a backup that
    /// starts in that moment would give up.
    public static func isHeld(in store: JSONStore) throws -> Bool {
        let descriptor = open(
            store.folder.appending(path: lockFile).path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else {
            // There has never been a backup.
            if errno == ENOENT { return false }
            throw POSIXFailure("open")
        }
        defer { close(descriptor) }
        // All zero means the whole file.
        var lock = flock()
        lock.l_type = Int16(F_WRLCK)
        guard fcntl(descriptor, F_GETLK, &lock) == 0 else { throw POSIXFailure("fcntl") }
        return lock.l_type != Int16(F_UNLCK)
    }
}
