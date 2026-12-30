import BackfetchCore
import Darwin
import Foundation
import Synchronization
import Testing

/// Waits until macOS lets this program open a volume that comes from a server, also from our own on this Mac.
///
/// macOS checks the permission for network volumes when a file or folder is opened. If a question of macOS to the user
/// is open, also about another program, the check can wait for its answer, and `open` with it, for ever. So the first
/// `open` is not made by the test itself.
///
/// - Parameter volume: must not need restic.
package func waitForAccess(
    to volume: URL, seconds: Double = 120, isolation: isolated (any Actor)? = #isolation,
    sourceLocation: SourceLocation = #_sourceLocation
) async throws {
    let answer = Answer()
    let path = volume.path
    Thread.detachNewThread {
        let descriptor = open(path, O_RDONLY | O_CLOEXEC)
        if descriptor >= 0 { close(descriptor) }
        answer.isThere.withLock { $0 = true }
    }
    try await waitUntil(
        "macOS does not let this program open the volume. Answer all questions of macOS on the screen, then try again.",
        seconds: seconds, sourceLocation: sourceLocation
    ) { answer.isThere.withLock { $0 } }
}

extension MountedBackups {
    /// See ``waitForAccess(to:seconds:isolation:sourceLocation:)``. Removes the volume if macOS does not let us in.
    package func waitForAccess() async throws {
        guard let folder else { return }
        do {
            try await BackfetchTestSupport.waitForAccess(to: folder)
        } catch {
            try? await stop()
            throw error
        }
    }
}

private final class Answer: Sendable {
    let isThere = Mutex(false)
}

/// Ends the whole test program, with an error, if one of these tests does not end. Nothing else can: a thread that waits
/// in `open` cannot be interrupted from inside.
package struct EndsHangs: SuiteTrait, TestTrait, TestScoping {
    package let isRecursive = true

    package func provideScope(
        for test: Test, testCase: Test.Case?,
        performing function: @Sendable @concurrent () async throws -> Void
    ) async throws {
        guard testCase != nil else { return try await function() }
        try await Self.run(test.name) { try await function() }
    }

    /// - Parameter seconds: only a test that hangs takes that long.
    package static func run(
        _ name: String, seconds: Double = 30 * 60, _ body: () async throws -> Void
    ) async throws {
        let end = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            guard end.wait(timeout: .now() + seconds) == .timedOut else { return }
            let text =
                "error: \(name) hangs, so all tests end here. VolumeAccess.swift names a possible reason.\n"
            FileHandle.standardError.write(Data(text.utf8))
            _exit(EXIT_FAILURE)
        }
        defer { end.signal() }
        try await body()
    }
}

extension Trait where Self == EndsHangs {
    /// See ``EndsHangs``.
    package static var endsHangs: Self { Self() }
}
