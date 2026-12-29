import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

struct BackupLockTests {
    private let scratch: Scratch
    private let store: JSONStore

    init() throws {
        scratch = try Scratch()
        store = try JSONStore(folder: scratch.url)
    }

    private var lockPath: String { scratch.url.appending(path: BackupLock.lockFile).path }

    /// The descriptors in this process that belong to the lock file.
    private func lockDescriptors() -> [Int32] {
        var lock = stat()
        guard stat(lockPath, &lock) == 0 else { return [] }
        return (0..<getdtablesize()).filter {
            var file = stat()
            return fstat($0, &file) == 0 && file.st_ino == lock.st_ino
                && file.st_dev == lock.st_dev
        }
    }

    @Test func onlyOneBackupRunsAtATime() throws {
        try BackupLock.run(in: store) {
            _ = #expect(throws: BackupLock.Busy.self) {
                try BackupLock.run(in: store) { Issue.record("ran twice") }
            }
        }
    }

    @Test func otherProcessesSeeTheLock() throws {
        func lockfExitCode() throws -> Int32 {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/lockf")
            process.arguments = ["-k", "-s", "-t", "0", lockPath, "/usr/bin/true"]
            try process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }
        #expect(try BackupLock.run(in: store) { try lockfExitCode() } == EX_TEMPFAIL)
        #expect(try lockfExitCode() == 0)
    }

    @Test func isReleasedAfterwardsAndTheFileStays() throws {
        struct Stop: Error {}
        func fileNumber() throws -> Int? {
            try FileManager.default.attributesOfItem(atPath: lockPath)[.systemFileNumber] as? Int
        }
        #expect(throws: Stop.self) {
            try BackupLock.run(in: store) { throw Stop() }
        }
        let before = try fileNumber()
        try BackupLock.run(in: store) {}
        #expect(try fileNumber() == before)
    }

    /// Otherwise a child that survives a killed backup would block all later ones.
    @Test func childProcessesDoNotInheritTheLock() throws {
        let flags = try BackupLock.run(in: store) {
            lockDescriptors().map { fcntl($0, F_GETFD) }
        }
        #expect(flags == [FD_CLOEXEC])
    }

    @Test func isFreeAtOnceEvenIfAChildHasACopy() throws {
        var copy: Int32 = -1
        try BackupLock.run(in: store) {
            copy = dup(try #require(lockDescriptors().first))
        }
        defer { close(copy) }
        #expect(throws: Never.self) { try BackupLock.run(in: store) {} }
    }

    /// A restore from a full disk rules out a backup, but is none itself. The app would otherwise show one.
    @Test func restoresShareTheLockAndLookLikeNoBackup() throws {
        try BackupLock.withoutJob(in: store) {
            try BackupLock.withoutJob(in: store) {}
            let isHeld = try BackupLock.isHeld(in: store)
            #expect(!isHeld)
            _ = #expect(throws: BackupLock.Busy.self) {
                try BackupLock.run(in: store) { Issue.record("ran meanwhile") }
            }
        }
        try BackupLock.run(in: store) {
            _ = #expect(throws: BackupLock.Busy.self) {
                try BackupLock.withoutJob(in: store) { Issue.record("ran meanwhile") }
            }
        }
    }

    // MARK: - Taking turns

    private func turn<T>(
        onWait: () -> Void = {}, shouldStop: () -> String? = { nil }, _ body: () throws -> T
    ) throws -> T? {
        try BackupLock.inTurn(in: store, onWait: onWait, shouldStop: shouldStop, body)
    }

    /// A class, because Swift 6.3 does not let several tasks use local atomics.
    private final class Counters: Sendable {
        let inside = Atomic(0)
        let most = Atomic(0)
        let turns = Atomic(0)
    }

    @Test func onlyOneHasItsTurnAndAllGetOne() async throws {
        let counters = Counters()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<5 {
                group.addTask { [store] in
                    try await onOwnThread { _ in
                        _ = try BackupLock.inTurn(
                            in: store, onWait: {}, shouldStop: { nil }
                        ) {
                            let now = counters.inside.add(1, ordering: .sequentiallyConsistent)
                                .newValue
                            counters.most.max(now, ordering: .sequentiallyConsistent)
                            usleep(50_000)
                            counters.inside.subtract(1, ordering: .sequentiallyConsistent)
                            counters.turns.add(1, ordering: .sequentiallyConsistent)
                        }
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(counters.most.load(ordering: .relaxed) == 1)
        #expect(counters.turns.load(ordering: .relaxed) == 5)
    }

    @Test func whoeverHasToWaitIsToldOnceAndCanBeStopped() throws {
        var waits = 0
        #expect(try turn(onWait: { waits += 1 }, { 1 }) == 1)
        #expect(waits == 0)
        try turn {
            var asked = 0
            let result = try turn(
                onWait: { waits += 1 },
                shouldStop: {
                    asked += 1
                    return asked == 3 ? "enough" : nil
                }, { Issue.record("ran twice") })
            #expect(result == nil && waits == 1 && asked == 3)
        }
        #expect(try turn { 2 } == 2)
    }

    /// The jobs of two destinations can both be there while one waits for the other.
    @Test func theTurnIsAnotherLockThanTheOneOfADestination() throws {
        try BackupLock.run(in: store) {
            let isHeld = try turn { try BackupLock.isHeld(in: store) }
            #expect(isHeld == true)
        }
        try turn {
            let isHeld = try BackupLock.isHeld(in: store)
            #expect(!isHeld)
        }
    }

    /// However a program ends, the next one can go on at once.
    @Test func aKilledProgramLetsGoOfItsTurn() throws {
        let path = scratch.url.appending(path: BackupLock.turnFile).path
        let ready = scratch.url.appending(path: "ready").path
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/perl")
        process.arguments = [
            "-e",
            "use Fcntl ':flock'; open(F, '>>', $ARGV[0]); flock(F, LOCK_EX); open(R, '>', $ARGV[1]); close(R); sleep",
            path, ready,
        ]
        try process.run()
        while !FileManager.default.fileExists(atPath: ready) { usleep(20_000) }
        #expect(try turn(shouldStop: { "busy" }, {}) == nil)
        kill(process.processIdentifier, SIGKILL)
        process.waitUntilExit()
        #expect(try turn(shouldStop: { "busy" }, {}) != nil)
    }
}
