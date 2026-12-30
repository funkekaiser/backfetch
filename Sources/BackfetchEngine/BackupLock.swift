import Foundation

/// Two locks of the system, which end with the process that has them, however that ends.
///
/// One in the folder of each destination says that its job is there. Another one, for all of them, lets only one backup
/// run at a time: so downloads from iCloud never get in each other's way, and restic needs its memory only once.
public enum BackupLock {
    /// Another job for the same destination is there, or a restore that rules one out.
    public struct Busy: Error, CustomStringConvertible {
        /// For the user.
        public var description: String {
            "A backup to this location or a restore from it is already running. Stop it, or try again when it has ended."
        }
    }

    package static let lockFile = "backup.lock"
    static let turnFile = "turn.lock"
    /// How often a waiting backup tries again, in seconds.
    private static let pause = 0.5

    /// Runs `body` while holding the lock of a destination, or throws ``Busy`` at once if another job has it.
    ///
    /// - Parameter store: the folder of the destination.
    public static func run<T>(in store: JSONStore, _ body: () throws -> T) throws -> T {
        try withFile(lockFile, in: store) { descriptor in
            guard try take(descriptor) else { throw Busy() }
            return try holding(descriptor, body)
        }
    }

    /// Runs `body` while no job for this destination is there, and none can begin. Throws ``Busy`` at once if there is one.
    ///
    /// For a restore that cannot lock the repository itself. Several can run at the same time, and ``isHeld(in:)`` does
    /// not take them for a backup.
    static func withoutJob<T>(in store: JSONStore, _ body: () throws -> T) throws -> T {
        try withFile(lockFile, in: store) { descriptor in
            guard try take(descriptor, LOCK_SH) else { throw Busy() }
            return try holding(descriptor, body)
        }
    }

    /// Waits until no other backup runs, to whatever destination, and none that waits comes first. Then runs `body`.
    ///
    /// Tries again and again instead of letting the system wait, because that could not be stopped.
    ///
    /// - Parameters:
    ///   - root: our own folder.
    ///   - onWait: called once if it has to wait.
    ///   - shouldStop: ends the waiting if it returns a reason.
    ///   - givesWay: asked while no other backup runs. Whether to let another one go first, and try again later.
    /// - Returns: nil if it was stopped before it had its turn.
    static func inTurn<T>(
        in root: JSONStore, onWait: () -> Void, shouldStop: () -> String?,
        givesWay: () -> Bool = { false }, _ body: () throws -> T
    ) throws -> T? {
        try withFile(turnFile, in: root) { descriptor in
            var isWaiting = false
            while true {
                if try take(descriptor) {
                    if !givesWay() { return try holding(descriptor, body) }
                    flock(descriptor, LOCK_UN)
                }
                if !isWaiting { onWait() }
                isWaiting = true
                if shouldStop() != nil { return nil }
                Thread.sleep(forTimeInterval: pause)
            }
        }
    }

    /// Whether the job of a destination is there, with a backup that runs or waits for its turn. Only asks and never
    /// takes the lock, not even for a moment: a backup that starts in that moment would give up.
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
        // A restore only shares it.
        return lock.l_type == Int16(F_WRLCK)
    }

    private static func withFile<T>(
        _ name: String, in store: JSONStore, _ body: (Int32) throws -> T
    ) throws -> T {
        // The file is never deleted while it could be in use. Otherwise two processes could lock two different files of
        // the same name. A child such as ssh must not inherit the lock, or it would keep it after we
        // were killed.
        let path = store.folder.appending(path: name).path
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXFailure("open") }
        defer { close(descriptor) }
        return try body(descriptor)
    }

    private static func take(_ descriptor: Int32, _ kind: Int32 = LOCK_EX) throws -> Bool {
        if flock(descriptor, kind | LOCK_NB) == 0 { return true }
        guard errno == EWOULDBLOCK else { throw POSIXFailure("flock") }
        return false
    }

    private static func holding<T>(_ descriptor: Int32, _ body: () throws -> T) throws -> T {
        // Closing alone is not enough: a process that is just being started somewhere else in the
        // program has a copy of the descriptor for a moment, and with it the lock.
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }
}
