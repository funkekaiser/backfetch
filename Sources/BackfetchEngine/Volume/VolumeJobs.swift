import Foundation

/// Runs restic for the volume: at most three at once, and at most two of them for contents, so that opening a folder
/// never waits for a large file.
///
/// Everything here is only called while holding `lock`.
final class VolumeJobs: @unchecked Sendable {
    /// Work without the lock. Returns what to do afterwards, with it.
    typealias Work = @Sendable () -> @Sendable () -> Void

    /// Protects the whole volume. Signalled after each job.
    let lock: NSCondition
    private var waiting: [(isForContents: Bool, work: Work)] = []
    private var running = 0
    private var runningForContents = 0
    /// Nothing new starts, and whatever runs should end.
    private(set) var isStopping = false

    init(lock: NSCondition) { self.lock = lock }

    func add(isForContents: Bool, _ work: @escaping Work) {
        waiting.append((isForContents, work))
        startNext()
    }

    func stop() {
        isStopping = true
        waiting = []
        lock.broadcast()
    }

    /// Whether no job is running any more.
    var isIdle: Bool { running == 0 }

    private func startNext() {
        while !isStopping, running < 3,
            let next = waiting.firstIndex(where: { !$0.isForContents || runningForContents < 2 })
        {
            let (isForContents, work) = waiting.remove(at: next)
            running += 1
            runningForContents += isForContents ? 1 : 0
            Thread.detachNewThread {
                let finish = work()
                self.lock.withLock {
                    finish()
                    self.running -= 1
                    self.runningForContents -= isForContents ? 1 : 0
                    self.startNext()
                    self.lock.broadcast()
                }
            }
        }
    }
}
