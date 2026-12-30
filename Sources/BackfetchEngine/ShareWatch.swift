import BackfetchCore
import Foundation
import Synchronization

/// Notices that the server with a shared folder no longer answers. Whoever uses such a folder then is held up inside
/// macOS without any limit, so somebody else has to ask.
final class ShareWatch: Sendable {
    private struct State {
        var isAsking = false
        var lastAsked: SuspendingClock.Instant?
        /// When the first of the questions was asked that have had no answer since.
        var silentSince: SuspendingClock.Instant?
        var isSilent = false
        var wasInterrupted = false
    }
    private let state = Mutex(State())
    private let limits: ShareLimits

    init(limits: ShareLimits) { self.limits = limits }

    /// Whether the server did not answer for too long. Call it about once a second while restic works. From time to
    /// time it asks again, on a thread of its own, and never twice at the same time.
    ///
    /// - Parameter ask: waits for the answer, but at most for ``ShareLimits/noSign``. False if there was none, which macOS
    ///   can also say at once.
    func isSilent(asking ask: @escaping @Sendable () -> Bool) -> Bool {
        let now = SuspendingClock.now
        let (isSilent, isDue) = state.withLock { state in
            let isDue =
                !state.isAsking && !state.isSilent
                && state.lastAsked.map { $0.duration(to: now) >= .seconds(limits.betweenSigns) }
                    ?? true
            if isDue { (state.isAsking, state.lastAsked) = (true, now) }
            return (state.isSilent, isDue)
        }
        if isDue { Thread.detachNewThread { self.record(ask(), since: now) } }
        return isSilent
    }

    private func record(_ isThere: Bool, since start: SuspendingClock.Instant) {
        let now = SuspendingClock.now
        state.withLock { state in
            state.isAsking = false
            if !isThere || start.duration(to: now) >= .seconds(limits.slowSign) {
                state.wasInterrupted = true
            }
            guard !isThere else {
                state.silentSince = nil
                return
            }
            let since = state.silentSince ?? start
            state.silentSince = since
            if since.duration(to: now) >= .seconds(limits.noSign) { state.isSilent = true }
        }
    }

    /// Something else has shown that the connection was interrupted.
    func recordInterruption() { state.withLock { $0.wasInterrupted = true } }

    /// Whether data may be missing at the server that it had already confirmed. Then a check has to follow.
    var wasInterrupted: Bool { state.withLock { $0.wasInterrupted } }
}

extension FullDisk.Space {
    /// Reads what `df -kP` prints. Nil if it is about another volume than the one that is mounted at `mountPoint`: without
    /// the share, it would be about this Mac.
    init?(df output: String, mountPoint: String) {
        guard let line = output.split(separator: "\n").last, line.hasSuffix(" " + mountPoint) else {
            return nil
        }
        // Size, used, free and percent used, from the right, because the name in front can contain spaces.
        let columns = line.dropLast(mountPoint.count).split(separator: " ").suffix(4)
        guard columns.count == 4, let size = columns.first.flatMap({ Int64($0) }),
            let free = columns.dropLast().last.flatMap({ Int64($0) }), size >= 0, free >= 0
        else { return nil }
        let (bytes, isTooMuch) = size.multipliedReportingOverflow(by: 1024)
        guard !isTooMuch else { return nil }
        self.init(free: min(free, size) * 1024, size: bytes)
    }
}
