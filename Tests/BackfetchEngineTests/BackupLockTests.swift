import Foundation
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
}
