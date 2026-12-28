import Foundation
import Testing

/// Runs the tests of a suite on threads of their own instead of the few that Swift shares between all tasks.
///
/// Most of the time these tests wait for restic, and restic itself waits, for example 0.2 seconds after it has
/// locked a repository. Swift has one thread per processor core and expects that nobody blocks them, so with
/// those, most tests would only wait for a free thread.
struct OwnThreads: SuiteTrait, TestTrait, TestScoping {
    let isRecursive = true

    func provideScope(
        for test: Test, testCase: Test.Case?,
        performing function: @Sendable @concurrent () async throws -> Void
    ) async throws {
        try await withTaskExecutorPreference(TestThreads.shared) { try await function() }
    }
}

extension Trait where Self == OwnThreads {
    static var ownThreads: Self { Self() }
}

/// A fixed number of threads, so that time limits in the tests still mean something.
private final class TestThreads: TaskExecutor, @unchecked Sendable {
    static let shared = TestThreads(count: 2 * ProcessInfo.processInfo.activeProcessorCount)

    /// Protects `waiting`.
    private let condition = NSCondition()
    private var waiting: [UnownedJob] = []

    private init(count: Int) {
        for _ in 0..<count { Thread.detachNewThread { self.work() } }
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        condition.withLock {
            waiting.append(job)
            condition.signal()
        }
    }

    private func work() {
        while true {
            let job = condition.withLock {
                while waiting.isEmpty { condition.wait() }
                return waiting.removeFirst()
            }
            // Without a pool, every file that Foundation opens would stay open.
            autoreleasepool { job.runSynchronously(on: asUnownedTaskExecutor()) }
        }
    }
}
