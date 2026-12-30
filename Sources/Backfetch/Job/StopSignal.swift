import BackfetchCore
import Foundation
import Synchronization

/// Turns the signal with which launchd stops the job into a reason for the backup to stop. macOS sends it for
/// "Stop", at logout and when the Mac is switched off.
final class StopSignal: Sendable {
    private let hasCome = Atomic(false)

    /// Listens from now on. Call it before there are other threads: they take over that the signal is blocked,
    /// and any that does not would end the whole program at once.
    ///
    /// - Parameters:
    ///   - limit: in seconds.
    ///   - onLimit: called if the program is still there that long after the signal.
    init(limit: TimeInterval, onLimit: @escaping @Sendable () -> Void) {
        var signals = sigset_t()
        sigemptyset(&signals)
        sigaddset(&signals, SIGTERM)
        pthread_sigmask(SIG_BLOCK, &signals, nil)
        let awaited = signals
        // A thread of its own always gets its turn, also if all others are held up.
        Thread.detachNewThread {
            var signals = awaited
            var signal: Int32 = 0
            while sigwait(&signals, &signal) != 0 {}
            self.hasCome.store(true, ordering: .relaxed)
            Thread.sleep(forTimeInterval: limit)
            onLimit()
        }
    }

    /// Why the backup should stop, or nil.
    @Sendable func reason() -> String? {
        hasCome.load(ordering: .relaxed) ? "It was stopped before it was finished." : nil
    }
}
