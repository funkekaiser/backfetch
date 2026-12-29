/// How far a running backup has got. Only for showing it: no decision depends on it.
public struct BackupProgress: Codable, Equatable, Sendable {
    /// What a backup does, in this order. A backup that is not followed by a tidy-up ends after ``backingUp``.
    public enum Phase: String, Codable, Sendable {
        /// Another backup is running, and only one runs at a time. Can take days, but nothing is wrong.
        case waiting
        /// Opening the repository and looking through the folders.
        case preparing
        /// restic is running.
        case backingUp
        /// Looking for damage in the repository.
        case checking
        /// Removing old backups and freeing space.
        case makingRoom
    }

    /// What it is doing now.
    public var phase: Phase
    /// restic's counters, or nil outside of ``Phase/backingUp`` and until there are some.
    public var counters: BackupMessage.Progress?

    /// Creates a value.
    public init(phase: Phase, counters: BackupMessage.Progress? = nil) {
        self.phase = phase
        self.counters = counters
    }
}
