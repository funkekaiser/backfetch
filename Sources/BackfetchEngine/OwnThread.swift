import Foundation
import Synchronization

/// Runs something that blocks on a thread of its own, because the threads that async code shares must never wait.
///
/// If the task is cancelled, `shouldStop` returns a reason. An error that `body` then throws becomes a
/// `CancellationError`. If it finishes all the same, its result counts.
func onOwnThread<T: Sendable>(
    _ body: @escaping @Sendable (_ shouldStop: @escaping @Sendable () -> String?) throws -> T
) async throws -> T {
    let isCancelled = Mutex(false)
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            Thread.detachNewThread {
                do {
                    continuation.resume(
                        returning: try body { isCancelled.withLock { $0 } ? "cancelled" : nil })
                } catch {
                    continuation.resume(
                        throwing: isCancelled.withLock { $0 } ? CancellationError() : error)
                }
            }
        }
    } onCancel: {
        isCancelled.withLock { $0 = true }
    }
}
