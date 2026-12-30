import BackfetchCore
import BackfetchTestSupport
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
    private func backUpToDisk(megabytes: Int = 10) throws -> (TestDisk, snapshotID: String) {
        // Not APFS, where macOS sometimes still has room for a small file on a full disk.
        let disk = try TestDisk(in: scratch.url, megabytes: megabytes + 30)
        try disk.attach(at: scratch.url.appending(path: "repo"))
        let repository = try test.setUp()
        try scratch.writeRandomFile("source/large", megabytes: megabytes)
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
        try await BackupLock.held(in: test.store) {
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

    /// The disk can also be pulled out. The words of restic do not say that, and they look like damage.
    @Test func saysThatTheBackupDiskWasDisconnected() async throws {
        // Of several parts, because restic can still read those that it has opened.
        let (disk, id) = try backUpToDisk(megabytes: 80)
        nonisolated(unsafe) let pulled = disk
        // Half a minute, because a busy Mac needs a while to eject the disk.
        let slow = try scratch.wrappedRestic(#"set -- --limit-download 2500 "$@""#)
        let result = try await destination(restic: slow).restore(
            [test.source], from: id, into: target
        ) { progress in
            guard progress.totalBytes > 0 else { return }
            #expect(throws: Never.self) { try pulled.detach() }
        }
        let words = try #require(result.explanation).words
        #expect(words.contains("disconnected during the restore"))
        #expect(!words.contains("does not know why"))
        #expect(result.explanation?.details != nil)
    }

    /// On a server, nobody knows who else could begin a clean-up.
    @Test func neverRestoresFromAServerWithoutALock() async throws {
        let repository = try test.setUp()
        #expect(try test.job.run().lastAttempt?.outcome == .complete(vanished: []))
        let id = try #require(try repository.snapshots().first).id
        try test.secrets.add("test-id", for: SecretName.s3KeyID)
        try test.secrets.add("test-secret", for: SecretName.s3Secret)
        // Reads the local repository in place of the server, which has no space for a lock.
        let restic = try scratch.wrappedRestic(
            #"""
            shift 2
            case " $* " in
              *" --no-lock "*) if [ "$command" = restore ]; then echo "$*" >> '\#(scratch.path(of: "unlocked"))'; fi ;;
              *" restore "*)
                echo 'unable to create lock in backend: write: no space left on device' >&2
                exit 1 ;;
            esac
            set -- --repo '\#(repository.restic.repository)' "$@"
            """#)
        let bucket = Destination.s3(
            try .init(
                endpoint: "https://s3.example.com", bucket: "backups", prefix: nil,
                region: "eu-central-1"))
        let configuration = Configuration(
            destination: bucket, repositoryID: try repository.open(), host: try ThisMac.id(),
            sources: [test.source], exclusions: [])
        let backups = OpenedBackups(
            connection: Connection(
                store: test.store, secrets: test.secrets, restic: restic,
                cacheDirectory: test.job.cacheDirectory), mayLock: true,
            configuration: configuration)
        await #expect {
            _ = try await backups.restore([test.source], from: id, into: target) { _ in }
        } throws: {
            guard case .restic(.other, let reason?) = $0 as? RepositoryError else { return false }
            return reason.contains("unable to create lock")
        }
        let unlocked =
            (try? String(contentsOfFile: scratch.path(of: "unlocked"), encoding: .utf8)) ?? ""
        // To find out how large everything is, nothing is read that a clean-up could remove for good.
        #expect(
            unlocked.split(separator: "\n").allSatisfy { $0.contains(" --dry-run ") })
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    // MARK: - To a place without enough space

    /// Backs up 60 MB, and returns the repository, slow enough to be stopped in between, and the backup.
    private func backUpMuch() throws -> (Repository, snapshotID: String) {
        var repository = try test.setUp()
        try scratch.writeRandomFile("source/large", megabytes: 60)
        #expect(try test.job.run().lastAttempt?.outcome == .complete(vanished: []))
        let id = try #require(try repository.snapshots().first).id
        // 30 seconds, because a busy Mac can be late with stopping it.
        repository.restic.executable = try scratch.wrappedRestic(
            #"set -- --limit-download 2000 "$@""#)
        repository.restic.environment["RESTIC_PROGRESS_FPS"] = "1"
        return (repository, id)
    }

    /// Otherwise restic would go on until the last byte, and leave files that are cut off.
    @Test func stopsAtOnceIfTheFilesDoNotFit() throws {
        let (repository, id) = try backUpMuch()
        let disk = try TestDisk(in: scratch.url, megabytes: 40)
        let place = scratch.url.appending(path: "small")
        try disk.attach(at: place)
        let free = try #require(Volumes.space(at: place.path)).free
        #expect {
            try repository.restore([test.source], from: id, into: place.appending(path: "restored"))
        } throws: {
            guard case .notEnoughSpace(let missing, _, let folder) = $0 as? RestoreError else {
                return false
            }
            return missing > 15_000_000 && missing < 65_000_000 - free / 2 && folder == nil
        }
        #expect(try #require(Volumes.space(at: place.path)).free > free - 1_000_000)
        for name in ["restored", "restored (not finished)"] {
            #expect(!FileManager.default.fileExists(atPath: place.path + "/" + name))
        }
        withExtendedLifetime(disk) {}
    }

    /// restic takes all the space of a file as soon as it makes it. So one large file could use what has to stay free,
    /// before restic has said how large everything is.
    @Test func aLargeFileNeverTakesTheSpaceThatHasToStayFree() throws {
        var (repository, id) = try backUpMuch()
        let disk = try TestDisk(in: scratch.url, megabytes: 100)
        let place = scratch.url.appending(path: "small")
        try disk.attach(at: place)
        let free = try #require(Volumes.space(at: place.path)).free
        #expect(free > 70_000_000)
        // As if this Mac had 2 GB and 30 MB left, on a disk where it does no harm.
        repository.spaceForRestore = { folder in
            Volumes.space(at: folder).map {
                .init(free: $0.free - free + 2_030_000_000, isOnThisMac: true)
            }
        }
        #expect {
            try repository.restore([test.source], from: id, into: place.appending(path: "restored"))
        } throws: {
            guard case .notEnoughSpace(let missing, true, nil) = $0 as? RestoreError else {
                return false
            }
            return missing > 29_000_000 && missing < 32_000_000
        }
        #expect(try #require(Volumes.space(at: place.path)).free > free - 1_000_000)
        withExtendedLifetime(disk) {}
    }

    /// Without free space, macOS and our own job no longer work.
    @Test func leavesSomeSpaceOnThisMac() throws {
        var (repository, id) = try backUpMuch()
        let isFilling = Mutex(false)
        let place = scratch.url.path
        repository.spaceForRestore = { folder in
            #expect(folder.hasPrefix(place))
            return .init(
                free: isFilling.withLock { $0 } ? 1_999_999_999 : 3_000_000_000, isOnThisMac: true)
        }
        let unfinished = RestoreResult.unfinished(target)
        // As if other programs took it meanwhile.
        repository.restic.onOutput = {
            if RestoreProgress(line: $0) != nil { isFilling.withLock { $0 = true } }
        }
        #expect(
            throws: RestoreError.notEnoughSpace(missing: 1, isOnThisMac: true, folder: unfinished)
        ) {
            try repository.restore([test.source], from: id, into: target)
        }
        #expect(FileManager.default.fileExists(atPath: unfinished.path))

        // Now it is known before the start.
        try FileManager.default.removeItem(at: unfinished)
        #expect {
            try repository.restore([test.source], from: id, into: target)
        } throws: {
            guard case .notEnoughSpace(let missing, true, nil) = $0 as? RestoreError else {
                return false
            }
            return missing > 60_000_000
        }
        #expect(!FileManager.default.fileExists(atPath: unfinished.path))
        #expect(!FileManager.default.fileExists(atPath: target.path))
    }

    /// Such as a USB stick.
    @Test func smallFilesFitOnASmallDisk() throws {
        let repository = try test.setUp()
        #expect(try test.job.run().lastAttempt?.outcome == .complete(vanished: []))
        let id = try #require(try repository.snapshots().first).id
        let disk = try TestDisk(in: scratch.url)
        let place = scratch.url.appending(path: "small")
        try disk.attach(at: place)
        #expect(
            try repository.restore([test.source], from: id, into: place.appending(path: "restored"))
                == .complete)
        withExtendedLifetime(disk) {}
    }

    @Test func knowsTheDiskOfThisMac() throws {
        #expect(Volumes.spaceForRestore(at: NSHomeDirectory())?.isOnThisMac == true)
        // Another volume that uses the same free space.
        #expect(Volumes.spaceForRestore(at: "/System/Volumes/Preboot")?.isOnThisMac == true)
        #expect(Volumes.spaceForRestore(at: scratch.path(of: "nowhere")) == nil)
        let disk = try TestDisk(in: scratch.url)
        let place = scratch.url.appending(path: "small")
        try disk.attach(at: place)
        #expect(Volumes.spaceForRestore(at: place.path)?.isOnThisMac == false)
        withExtendedLifetime(disk) {}
    }
}
