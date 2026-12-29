import BackfetchCore
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

/// Restores from a full disk, and to one that is too small.
@Suite(.ownThreads)
struct RestoreSpaceTests {
    private let test: BackupJobTests
    private var scratch: Scratch { test.scratch }
    private var target: URL { scratch.url.appending(path: "restored") }

    init() throws { test = try BackupJobTests() }

    private func destination(restic: URL? = nil) throws -> LiveDestination {
        LiveBackend(
            root: test.root, secrets: test.secrets, restic: restic ?? test.job.restic,
            cacheDirectory: test.job.cacheDirectory,
            // Never the real one.
            launchJobs: LaunchJobs(
                program: try scratch.fakeApp(), folder: scratch.url.appending(path: "LaunchAgents"),
                launchctl: URL(filePath: "/usr/bin/false")),
            home: test.source, confirmOwner: {}
        ).live(test.id)
    }

    // MARK: - From a full disk

    /// Makes a backup on a disk of its own and returns it. The disk is there as long as the object.
    private func backUpToDisk() throws -> (TestDisk, snapshotID: String) {
        // Not APFS, where macOS sometimes still has room for a small file on a full disk.
        let disk = try TestDisk(in: scratch.url, megabytes: 40)
        try disk.attach(at: scratch.url.appending(path: "repo"))
        let repository = try test.setUp()
        try scratch.writeRandomFile("source/large", megabytes: 10)
        #expect(try test.job.run().lastAttempt?.outcome == .complete(vanished: []))
        return (disk, try #require(try repository.snapshots().first).id)
    }

    /// restic cannot write its lock there, but everything can be read. While it reads without one, a clean-up could
    /// remove what it needs, as soon as there is space again.
    @Test func restoresFromADiskThatIsFullToTheLastByteWhileNoBackupCanBegin() async throws {
        let (disk, id) = try backUpToDisk()
        try fillDisk(with: scratch.path(of: "repo/other files"))
        let slow = try scratch.wrappedRestic(#"set -- --limit-download 3000 "$@""#)
        let store = test.store
        let seen = Mutex<[Bool]>([])
        let result = try await destination(restic: slow).restore(
            [test.source], from: id, into: target
        ) { _ in
            let isRuledOut =
                (try? BackupLock.run(in: store) {}) == nil
                && (try? BackupLock.isHeld(in: store)) == false
            seen.withLock { $0.append(isRuledOut) }
        }
        #expect(result == .complete)
        #expect(seen.withLock { !$0.isEmpty && $0.allSatisfy(\.self) })
        #expect(
            FileManager.default.contentsEqual(
                atPath: test.source, andPath: target.path + test.source))
        #expect(throws: Never.self) { try BackupLock.run(in: store) {} }
        withExtendedLifetime(disk) {}
    }

    @Test func doesNotRestoreFromAFullDiskWhileABackupIsThere() async throws {
        let (disk, id) = try backUpToDisk()
        try fillDisk(with: scratch.path(of: "repo/other files"))
        let destination = try destination()
        try await BackupLock.running(in: test.store) {
            await #expect(throws: RestoreError.backupRunning) {
                try await destination.restore([test.source], from: id, into: target) { _ in }
            }
        }
        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect(!FileManager.default.fileExists(atPath: RestoreResult.unfinished(target).path))
        withExtendedLifetime(disk) {}
    }

    /// A check or a clean-up by somebody else, for example with restic itself.
    @Test func doesNotRestoreFromAFullDiskThatIsLocked() async throws {
        let (disk, id) = try backUpToDisk()
        let check = try scratch.startSlowRestic(["check", "--read-data"])
        defer {
            check.send(SIGKILL)
            _ = check.waitForExit(seconds: 10)
        }
        try fillDisk(with: scratch.path(of: "repo/other files"))
        let destination = try destination()
        await #expect(throws: RestoreError.beingChecked) {
            try await destination.restore([test.source], from: id, into: target) { _ in }
        }
        #expect(!FileManager.default.fileExists(atPath: target.path))
        withExtendedLifetime(disk) {}
    }
}
