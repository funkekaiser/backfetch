import BackfetchCore
import BackfetchTestSupport
import Foundation
import Testing

@testable import BackfetchEngine

struct LogFileTests {
    let scratch: Scratch
    let log: LogFile

    init() throws {
        scratch = try Scratch()
        log = LogFile(folder: scratch.url)
    }

    private func lines() throws -> [Substring] {
        try String(contentsOf: log.url, encoding: .utf8).split(separator: "\n")
    }

    @Test func linesAreAddedAtTheEnd() throws {
        log.write(.checkStarted)
        log.write(.checkEnded(nil))
        let lines = try lines()
        #expect(lines.count == 3)
        #expect(lines[0] + "\n" == LogFile.header)
        #expect(lines[1].hasSuffix("Check started.") && lines[2].hasSuffix("no damage found."))
        var info = stat()
        #expect(stat(log.url.path, &info) == 0 && info.st_mode & 0o777 == 0o600)
    }

    @Test func ifItIsFullTheOlderHalfGoes() throws {
        let old = (0..<30_000).map { "line \($0) of an old log\n" }.joined()
        try Data(old.utf8.suffix(LogFile.limit)).write(to: log.url)
        log.write(.checkStarted)
        let text = try Data(contentsOf: log.url)
        #expect(text.count > LogFile.limit / 3 && text.count <= LogFile.limit)
        let lines = try lines()
        #expect(lines[0] + "\n" == LogFile.header)
        #expect(lines.last?.hasSuffix("Check started.") == true)
        // The newest ones, whole and without a gap.
        let kept = lines.dropFirst().dropLast()
        let first = 30_000 - kept.count
        #expect(Array(kept) == (first..<30_000).map { "line \($0) of an old log" })
    }

    @Test func aMuchTooLargeFileBecomesSmallAgain() throws {
        try Data(repeating: UInt8(ascii: "x"), count: 3 * LogFile.limit).write(to: log.url)
        log.write(.checkStarted)
        #expect(try lines().count == 2)
    }

    /// Each call opens the file anew, so for the system they are as separate as processes.
    @Test func severalWritersLoseNothing() throws {
        // Full in the middle of it.
        let old = String(repeating: "old line\n", count: (LogFile.limit - 2_000) / 9)
        try Data(old.utf8).write(to: log.url)
        var log = log
        // The others may be held up on a busy Mac.
        log.patience = 6_000
        DispatchQueue.concurrentPerform(iterations: 100) { [log] _ in log.write(.checkStarted) }
        let lines = try lines()
        #expect(lines.filter { $0.hasSuffix("  Check started.") }.count == 100)
        #expect(
            lines.allSatisfy {
                $0 == "old line" || $0.hasSuffix("  Check started.") || $0 + "\n" == LogFile.header
            })
    }

    /// Whatever is wrong, the caller goes on, and nothing else is changed.
    @Test func whatCannotBeWrittenIsLeftOut() throws {
        LogFile(folder: scratch.url.appending(path: "missing")).write(.checkStarted)

        try scratch.write("mine", to: "other.txt")
        try FileManager.default.createSymbolicLink(
            at: log.url, withDestinationURL: scratch.url.appending(path: "other.txt"))
        log.write(.checkStarted)
        #expect(
            try String(contentsOf: scratch.url.appending(path: "other.txt"), encoding: .utf8)
                == "mine")

        try FileManager.default.removeItem(at: log.url)
        #expect(mkfifo(log.url.path, 0o600) == 0)
        log.write(.checkStarted)

        try FileManager.default.removeItem(at: log.url)
        log.write(.checkStarted)
        let before = try lines()
        let other = open(log.url.path, O_RDWR | O_CLOEXEC)
        #expect(flock(other, LOCK_EX) == 0)
        log.write(.checkEnded(nil))
        flock(other, LOCK_UN)
        close(other)
        #expect(try lines() == before)
    }

    @Test func errorsLoseTheirWords() {
        let reason = "open /Users/somebody/x"
        #expect(
            LogProblem(RepositoryError.restic(.other(1), reason: reason)) == .restic(.other(1)))
        #expect(
            LogProblem(RepositoryError.restic(.other(1), reason: "dial tcp: \(reason)"))
                == .known(.noConnection))
        #expect(LogProblem(RepositoryError.damaged(reason)) == .damaged)
        #expect(
            LogProblem(RepositoryError.unexpectedOutput(reason))
                == LogProblem(RepositoryError.unexpectedOutput("")))
    }
}
