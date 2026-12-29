import Foundation
import Synchronization
import Testing

/// Runs the tests of a suite on threads of their own instead of the few that Swift shares between all tasks.
///
/// Most of the time these tests wait for restic, and restic itself waits, for example 0.2 seconds after it has
/// locked a repository. Swift has one thread per processor core and expects that nobody blocks them, so with
/// those, most tests would only wait for a free thread.
struct OwnThreads: SuiteTrait, TestTrait, TestScoping {
    let isRecursive = true

    @TaskLocal private static var hasPlace = false

    func provideScope(
        for test: Test, testCase: Test.Case?,
        performing function: @Sendable @concurrent () async throws -> Void
    ) async throws {
        // A suite has no place of its own, and a test only one, even if it gets this trait twice.
        if testCase == nil || Self.hasPlace {
            return try await withTaskExecutorPreference(TestThreads.shared) { try await function() }
        }
        await TestPlaces.shared.take()
        defer { TestPlaces.shared.leave() }
        try await Self.$hasPlace.withValue(true) {
            try await withTaskExecutorPreference(TestThreads.shared) { try await function() }
        }
    }
}

extension Trait where Self == OwnThreads {
    static var ownThreads: Self { Self() }
}

/// Lets only as many tests begin as there are threads. Otherwise all of them begin at once, and each waits for the
/// others between its steps, for minutes on a Mac with few cores. Time limits in the tests then mean nothing.
private final class TestPlaces: Sendable {
    static let shared = TestPlaces()

    private struct State {
        var free = TestThreads.count
        var waiting: [CheckedContinuation<Void, Never>] = []
    }
    private let state = Mutex(State())

    func take() async {
        await withCheckedContinuation { continuation in
            let isFree = state.withLock { state in
                if state.free == 0 {
                    state.waiting.append(continuation)
                    return false
                }
                state.free -= 1
                return true
            }
            if isFree { continuation.resume() }
        }
    }

    func leave() {
        let next = state.withLock { state -> CheckedContinuation<Void, Never>? in
            if state.waiting.isEmpty {
                state.free += 1
                return nil
            }
            return state.waiting.removeFirst()
        }
        next?.resume()
    }
}

/// A fixed number of threads, so that time limits in the tests still mean something.
private final class TestThreads: TaskExecutor, @unchecked Sendable {
    static let count = 2 * ProcessInfo.processInfo.activeProcessorCount
    static let shared = TestThreads(count: count)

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
