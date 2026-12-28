import Foundation
import Testing

@testable import BackfetchEngine

struct BackupLockTests {
    private let scratch: Scratch
    private let store: JSONStore
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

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
        try BackupLock.run(in: store, now: now) { _ in
            #expect(throws: BackupLock.Busy.self) {
                try BackupLock.run(in: store, now: now) { _ in Issue.record("ran twice") }
            }
            // The refused attempt must not touch the record of the one that is running.
            let record = try store.read(
                BackupLock.RunningRecord.self, from: BackupLock.recordFile)
            #expect(record == .init(start: now))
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
        #expect(try BackupLock.run(in: store, now: now) { _ in try lockfExitCode() } == EX_TEMPFAIL)
        #expect(try lockfExitCode() == 0)
    }

    @Test func isReleasedAfterwardsAndTheFileStays() throws {
        struct Stop: Error {}
        func fileNumber() throws -> Int? {
            try FileManager.default.attributesOfItem(atPath: lockPath)[.systemFileNumber] as? Int
        }
        #expect(throws: Stop.self) {
            try BackupLock.run(in: store, now: now) { _ in throw Stop() }
        }
        let before = try fileNumber()
        let interrupted = try BackupLock.run(in: store, now: now) { $0 }
        #expect(interrupted == nil)
        #expect(try fileNumber() == before)
    }

    /// Otherwise a child that survives a killed backup would block all later ones.
    @Test func childProcessesDoNotInheritTheLock() throws {
        let flags = try BackupLock.run(in: store, now: now) { _ in
            lockDescriptors().map { fcntl($0, F_GETFD) }
        }
        #expect(flags == [FD_CLOEXEC])
    }

    @Test func isFreeAtOnceEvenIfAChildHasACopy() throws {
        var copy: Int32 = -1
        try BackupLock.run(in: store, now: now) { _ in
            copy = dup(try #require(lockDescriptors().first))
        }
        defer { close(copy) }
        #expect(throws: Never.self) { try BackupLock.run(in: store, now: now) { _ in } }
    }

    @Test func theNextRunLearnsOnceThatOneWasKilled() throws {
        // What a killed run leaves behind: its record, but no lock.
        let killed = BackupLock.RunningRecord(start: now.addingTimeInterval(-3600))
        try store.write(killed, to: BackupLock.recordFile)
        #expect(try BackupLock.run(in: store, now: now) { $0 } == killed)
        #expect(try BackupLock.run(in: store, now: now) { $0 } == nil)
    }

    /// Its content matters less than the next backup, which would otherwise never run again.
    @Test(arguments: ["", "[]", #"{"start": "yesterday"}"#])
    func aDamagedRecordCountsAsKilledAndDoesNotStopBackups(content: String) throws {
        try scratch.write(content, to: BackupLock.recordFile)
        #expect(try BackupLock.run(in: store, now: now) { $0 } == .init(start: nil))
        #expect(try BackupLock.run(in: store, now: now) { $0 } == nil)
    }
}
