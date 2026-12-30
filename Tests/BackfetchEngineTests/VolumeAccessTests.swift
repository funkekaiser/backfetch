import BackfetchTestSupport
import Darwin
import Foundation
import Testing

/// The help for tests that open something on a volume. Opening a pipe that nobody writes to waits for ever, as macOS
/// does while a question about a permission is open.
struct VolumeAccessTests {
    private static func makePipe(in scratch: Scratch) throws -> URL {
        let pipe = scratch.url.appending(path: "pipe")
        guard mkfifo(pipe.path, 0o600) == 0 else { throw POSIXError(.EIO) }
        return pipe
    }

    @Test func aTestSaysWhyItCannotOpenAVolume() async throws {
        let scratch = try Scratch()
        let pipe = try Self.makePipe(in: scratch)
        try await withKnownIssue {
            try await waitForAccess(to: pipe, seconds: 1)
        } matching: {
            $0.error != nil || $0.comments.contains { "\($0)".contains("questions of macOS") }
        }
        // Lets the other thread go on.
        let end = open(pipe.path, O_WRONLY | O_NONBLOCK)
        #expect(end >= 0)
        close(end)
        try await waitForAccess(to: scratch.url)
    }

    @Test func aTestThatHangsEndsAll() async {
        await #expect(processExitsWith: .exitCode(EXIT_FAILURE)) {
            let scratch = try Scratch()
            let pipe = try Self.makePipe(in: scratch)
            try await EndsHangs.run("a test", seconds: 1) { _ = open(pipe.path, O_RDONLY) }
        }
    }
}
