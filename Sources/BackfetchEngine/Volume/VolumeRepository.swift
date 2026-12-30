import BackfetchCore
import OSLog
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
            Self.note(error)
            // If there is none, what went wrong first is the reason.
            guard old.shouldStop() == nil, var new = try? renew(old) else { throw error }
            new.shouldStop = old.shouldStop
            new.restic.timeToStop = old.restic.timeToStop
            current.withLock { [new] in $0 = new }
            do {
                return try body(new)
            } catch {
                Self.note(error)
                throw error
            }
        }
    }

    private static let log = Logger(subsystem: "app.backfetch", category: "volume")

    /// Finder can only say that something cannot be read. What went wrong can contain names of files.
    private static func note(_ error: any Error) {
        let details = Explanation(error).details ?? "\(error)"
        log.error("\(kind(of: error), privacy: .public): \(details, privacy: .private)")
    }

    /// What everybody may know about a failure.
    static func kind(of error: any Error) -> String {
        switch error {
        case RepositoryError.restic(let failure, _): "restic: \(failure)"
        case RepositoryError.noAnswer: "no answer"
        case RepositoryError.unexpectedOutput: "unexpected output"
        default: "\(type(of: error))"
        }
    }
}
