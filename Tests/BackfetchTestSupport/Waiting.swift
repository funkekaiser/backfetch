import Foundation
import Testing

private struct TookTooLong: Error {
    /// The error alone would not say where in the test it was.
    init(_ what: Comment, _ location: SourceLocation) {
        Issue.record(what, sourceLocation: location)
    }
}

/// Waits as long as it takes, up to a limit that only a broken program reaches. Does not block the thread.
package func waitUntil(
    _ what: @autoclosure () -> Comment = "it did not happen in time", seconds: Double = 300,
    isolation: isolated (any Actor)? = #isolation,
    sourceLocation: SourceLocation = #_sourceLocation, _ isTrue: () async throws -> Bool
) async throws {
    let limit = ContinuousClock.now + .seconds(seconds)
    while try await !isTrue() {
        if ContinuousClock.now > limit { throw TookTooLong(what(), sourceLocation) }
        try await Task.sleep(for: .milliseconds(20))
    }
}

/// The same for a test on a thread of its own, which it blocks.
package func blockUntil(
    _ what: @autoclosure () -> Comment = "it did not happen in time",
    sourceLocation: SourceLocation = #_sourceLocation, _ isTrue: () throws -> Bool
) throws {
    let limit = ContinuousClock.now + .seconds(300)
    while try !isTrue() {
        if ContinuousClock.now > limit { throw TookTooLong(what(), sourceLocation) }
        usleep(20_000)
    }
}
