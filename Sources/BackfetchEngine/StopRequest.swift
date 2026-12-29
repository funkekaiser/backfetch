import Foundation
import Synchronization

/// Passes on that the backup should stop. Most steps end at once. The short ones that finish a backup or
/// clean up after it get a little longer, because without them a good backup would count as failed.
final class StopRequest: Sendable {
    private let ask: @Sendable () -> String?
    private let grace: Duration
    private let limit: Duration
    private let firstAsked = Mutex<ContinuousClock.Instant?>(nil)

    /// - Parameters:
    ///   - grace: how much longer than all others the short steps get, in seconds.
    ///   - limit: how long after a stop restic may still run, in seconds, whatever it does.
    init(
        grace: TimeInterval, limit: TimeInterval = ResticRunner.usualTimeToStop,
        _ ask: @escaping @Sendable () -> String?
    ) {
        self.ask = ask
        self.grace = .seconds(grace)
        self.limit = .seconds(limit)
    }

    /// The reason to stop, or nil.
    @Sendable func now() -> String? {
        guard let reason = ask() else { return nil }
        firstAsked.withLock { $0 = $0 ?? .now }
        return reason
    }

    /// The same, but only once the short steps have had their time as well.
    @Sendable func afterGrace() -> String? {
        guard let reason = now(), let first = firstAsked.withLock({ $0 }),
            first.duration(to: .now) >= grace
        else { return nil }
        return reason
    }

    /// How many seconds restic may take to end by itself. The time counts from the stop on, for all commands together,
    /// because macOS kills the job a minute after it.
    @Sendable func timeLeft() -> TimeInterval {
        guard let first = firstAsked.withLock({ $0 }) else { return limit / .seconds(1) }
        return max(0, (limit - first.duration(to: .now)) / .seconds(1))
    }
}
