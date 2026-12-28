import BackfetchCore
import Foundation
import Synchronization

/// Evicts files while the backup is still running, as soon as restic is done with each of them: the
/// local copy is removed, the file itself stays in iCloud.
///
/// Only files that the scan saw as iCloud-only. What is in a folder that was iCloud-only itself is
/// unknown, so files there stay on this Mac: the user could have put them there meanwhile.
///
/// Whether evicting works is not important for the backup: at worst, a file stays on this Mac.
final class EvictionQueue: Sendable {
    /// Evicting takes up to a second per file, so several are done at once.
    private static let parallel = 8

    private let files: [String: ICloudFile]
    private let eviction: Eviction
    private let slots = DispatchSemaphore(value: parallel)
    private let group = DispatchGroup()
    /// Set when macOS no longer answers. The backup goes on without evicting.
    private let isStuck = Mutex(false)
    private let patience: TimeInterval
    private let shouldStop: @Sendable () -> String?

    /// - Parameter shouldStop: asked about once a second while waiting. With a reason, waiting ends.
    init(
        scan: ICloudScan, eviction: Eviction, patience: TimeInterval = 60,
        shouldStop: @escaping @Sendable () -> String? = { nil }
    ) {
        self.patience = patience
        self.shouldStop = shouldStop
        files = Dictionary(scan.files.map { ($0.path, $0) }) { first, _ in first }
        self.eviction = eviction
    }

    /// Takes a file that restic has finished. Waits while too many others are being evicted.
    func add(_ path: String) {
        guard let file = files[path], !isStuck.withLock({ $0 }) else { return }
        guard wait({ slots.wait(timeout: $0) }) else {
            isStuck.withLock { $0 = true }
            return
        }
        group.enter()
        // Not a dispatch queue: that starts nothing while its shared threads are all blocked.
        Thread.detachNewThread { [self] in
            _ = eviction.run(file)
            slots.signal()
            group.leave()
        }
    }

    /// Waits until everything is done, unless macOS no longer answers.
    func finish() { _ = wait { group.wait(timeout: $0) } }

    /// Returns whether it was worth waiting.
    private func wait(_ attempt: (DispatchTime) -> DispatchTimeoutResult) -> Bool {
        let start = SuspendingClock.now
        while attempt(.now() + min(1, patience)) == .timedOut {
            if shouldStop() != nil || start.duration(to: .now) >= .seconds(patience) {
                return false
            }
        }
        return true
    }
}
