import Synchronization

/// The way to the backups of an open volume, which can be there for days. Meanwhile, macOS can have connected the disk
/// at another place, or the user can have entered a new login.
final class VolumeRepository: Sendable {
    /// Nil if the way is still the same as that of this one.
    typealias Renewal = @Sendable (Repository) throws -> Repository?

    private let current: Mutex<Repository>
    private let renew: Renewal

    init(_ repository: Repository, renew: @escaping Renewal = { _ in nil }) {
        current = Mutex(repository)
        self.renew = renew
    }

    /// Runs this, and once more if it fails and there is a new way by now.
    func use<Result>(_ body: (Repository) throws -> Result) throws -> Result {
        let old = current.withLock { $0 }
        do {
            return try body(old)
        } catch {
            // If there is none, what went wrong first is the reason.
            guard old.shouldStop() == nil, var new = try? renew(old) else { throw error }
            new.shouldStop = old.shouldStop
            new.restic.timeToStop = old.restic.timeToStop
            current.withLock { [new] in $0 = new }
            return try body(new)
        }
    }
}
