import BackfetchCore
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

/// Whole backups with the real restic and a folder as destination.
struct BackupJobTests {
    let scratch: Scratch
    let store: JSONStore
    let secrets = InMemorySecretStore()
    let source: String

    init() throws {
        scratch = try Scratch()
        store = try JSONStore(folder: scratch.url.appending(path: "Application Support"))
        source = scratch.path(of: "source")
        try scratch.write("one", to: "source/one.txt")
        try secrets.add("test-password", for: SecretName.recoveryKey)
    }

    var job: BackupJob {
        BackupJob(
            store: store, secrets: secrets, restic: scratch.restic().executable,
            cacheDirectory: scratch.url.appending(path: "cache"), home: source)
    }

    /// Does what setup will do, and returns the repository.
    @discardableResult
    func setUp(exclusions: [Exclusion] = []) throws -> Repository {
        try scratch.createQuickRepository()
        let destination = Destination.folder(
            try Volumes.destination(for: scratch.url.appending(path: "repo")))
        let connection = Connection(
            store: store, secrets: secrets, restic: job.restic, cacheDirectory: job.cacheDirectory)
        let repository = Repository(
            restic: try #require(
                try connection.runner(for: destination, password: "test-password")))
        try save(
            Configuration(
                destination: destination, repositoryID: try repository.open(),
                host: try ThisMac.id(),
                sources: [source], exclusions: exclusions))
        return repository
    }

    func save(_ configuration: Configuration) throws {
        try store.write(configuration, to: FileName.config)
    }

    func configuration() throws -> Configuration {
        try #require(try store.read(Configuration.self, from: FileName.config))
    }

    func changeStatus(_ change: (inout Status) -> Void) throws {
        var status = try store.read(Status.self, from: FileName.status) ?? Status()
        change(&status)
        try store.write(status, to: FileName.status)
    }

    /// As if the last check had been a week ago.
    func makeTidyUpDue() throws {
        try changeStatus { $0.planTidyUp(now: .now - 8 * 24 * 60 * 60, wasCheckClean: true) }
    }

    @Test func aCompleteBackupIsLabelledAndRemembered() throws {
        let repository = try setUp()
        let status = try job.run()
        #expect(status.lastAttempt?.outcome == .complete(vanished: []))
        #expect(status.lastComplete != nil)
        #expect(status.nextTidyUp != nil && status.tidyUpProblem == nil)
        #expect(try store.read(Status.self, from: FileName.status) == status)
        #expect(try repository.snapshots().map(\.tags) == [["backfetch", "finished", "complete"]])
    }

    @Test func anUnreadableFileMakesItIncompleteAndTheNextRunRecovers() throws {
        let repository = try setUp()
        try scratch.write("secret", to: "source/locked.txt")
        let locked = scratch.path(of: "source/locked.txt")
        #expect(chmod(locked, 0) == 0)
        let first = try job.run()
        guard case .incomplete(let missed) = first.lastAttempt?.outcome else {
            Issue.record("expected incomplete, got \(first)")
            return
        }
        #expect(missed.map(\.path) == [locked])
        #expect(first.lastComplete == nil && first.lastSnapshot != nil)
        #expect(try repository.snapshots().map(\.isComplete) == [false])

        #expect(chmod(locked, 0o600) == 0)
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
    }

    @Test func aMissingSourceIsNamed() throws {
        try setUp()
        var changed = try configuration()
        changed.sources.append(scratch.path(of: "gone"))
        try save(changed)
        guard case .incomplete(let missed) = try job.run().lastAttempt?.outcome else {
            Issue.record("expected incomplete")
            return
        }
        #expect(missed.map(\.path) == [scratch.path(of: "gone")])
    }

    @Test func aMissingRepositoryIsAFailureAndIsNotCreatedAgain() throws {
        try setUp()
        let repo = scratch.url.appending(path: "repo")
        try FileManager.default.removeItem(at: repo)
        guard case .failed = try job.run().lastAttempt?.outcome else {
            Issue.record("expected a failure")
            return
        }
        #expect(!FileManager.default.fileExists(atPath: repo.path))
    }

    @Test func anotherRepositoryAtTheSamePlaceIsRefused() throws {
        let repository = try setUp()
        var changed = try configuration()
        changed.repositoryID = String(repeating: "0", count: 64)
        try save(changed)
        let outcome = try job.run().lastAttempt?.outcome
        #expect(outcome == .failed(reason: WrongRepository().description))
        #expect(try repository.snapshots().isEmpty)
    }

    /// Two Macs with the same settings would remove each other's locks and backups. Migration Assistant, for
    /// example, copies the settings.
    @Test func settingsFromAnotherMacAreRefusedBeforeAnythingIsTouched() throws {
        let repository = try setUp()
        var changed = try configuration()
        changed.host = "another Mac"
        try save(changed)
        var job = job
        job.restic = try scratch.wrappedRestic("")
        #expect(
            try job.run().lastAttempt?.outcome
                == .failed(reason: SettingsFromElsewhere().description))
        #expect(!FileManager.default.fileExists(atPath: scratch.path(of: "calls")))
        #expect(try repository.snapshots().isEmpty)
    }

    @Test func aDisconnectedDiskMeansWaiting() throws {
        try setUp()
        var changed = try configuration()
        changed.destination = .folder(try .init(volume: UUID(), path: "repo"))
        try save(changed)
        let status = try job.run()
        #expect(status.lastAttempt?.outcome == .waitingForDisk)
        #expect(status.lastSnapshot == nil)
    }

    @Test func aReadOnlyDestinationFailsAtOnce() throws {
        try setUp()
        let locks = scratch.path(of: "repo/locks")
        #expect(chmod(locks, 0o500) == 0)
        defer { chmod(locks, 0o700) }
        let outcome = try job.run().lastAttempt?.outcome
        #expect(outcome == .failed(reason: ReadOnlyDestination().description))
    }

    @Test func stoppingIsAFailureWithTheReason() throws {
        let repository = try setUp()
        // Large enough to take longer than the second between two checks.
        try scratch.createSparseFile("source/big", gigabytes: 40)
        let isRunning = Mutex(false)
        let status = try job.run(
            onProgress: { if $0.counters != nil { isRunning.withLock { $0 = true } } },
            shouldStop: { isRunning.withLock { $0 } ? "You stopped it." : nil })
        #expect(isRunning.withLock { $0 })
        #expect(status.lastAttempt?.outcome == .failed(reason: "You stopped it."))
        #expect(try repository.snapshots().isEmpty)
        try repository.check(part: "1/1")
    }

    @Test func aRunThatWasCutShortIsRememberedUntilThereIsASnapshot() throws {
        try setUp()
        let connected = try configuration()
        var disconnected = connected
        disconnected.destination = .folder(try .init(volume: UUID(), path: "repo"))
        try save(disconnected)
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        try store.write(BackupLock.RunningRecord(start: start), to: BackupLock.recordFile)

        let waiting = try job.run()
        #expect(waiting.lastAttempt?.outcome == .waitingForDisk)
        #expect(waiting.cutShort == start)
        #expect(try store.read(BackupLock.RunningRecord.self, from: BackupLock.recordFile) == nil)

        try save(connected)
        #expect(try job.run().cutShort == nil)
    }

    @Test func withoutSetupItSaysSo() throws {
        #expect(throws: NotSetUp.self) { try job.run() }
    }

    /// Backups must go on, and what the file contained may help to find out what happened.
    @Test func anUnreadableStatusIsPutAsideAndTheBackupGoesOn() throws {
        try setUp()
        try scratch.write("{ not a status", to: "Application Support/status.json")
        let status = try job.run()
        #expect(status.lastAttempt?.outcome == .complete(vanished: []))
        #expect(try store.read(Status.self, from: FileName.status) == status)
        let kept = try FileManager.default.contentsOfDirectory(atPath: store.folder.path)
            .filter { $0.hasPrefix("status.json.unreadable-") }
        #expect(kept.count == 1)
        for name in kept {
            let file = store.folder.appending(path: name)
            #expect(try String(contentsOf: file, encoding: .utf8) == "{ not a status")
        }
    }

    /// For example a status from another version. Otherwise the next check would read another part of the
    /// data, find nothing, and old backups would be removed although there is damage.
    @Test func knownDamageIsNotForgottenWithAnUnreadableStatus() throws {
        try setUp()
        try scratch.write(
            #"{"lastAttempt":{"new":1},"cleanChecks":3,"damage":"pack x does not exist"}"#,
            to: "Application Support/status.json")
        let arguments = scratch.path(of: "arguments")
        var job = job
        job.restic = try scratch.wrappedRestic(
            "if [ $command = check ]; then echo \"$@\" >> '\(arguments)'; \(Scratch.reportDamage); fi"
        )
        let status = try job.run()
        #expect(status.lastAttempt?.outcome == .incomplete(missed: []))
        #expect(status.damage != nil && status.cleanChecks == 3 && status.lastComplete == nil)
        let part = try configuration().destination.checkPart(cleanChecks: 3)
        #expect(try String(contentsOfFile: arguments, encoding: .utf8).contains(part))
        #expect(try scratch.calls(of: "forget") == 0)
    }

    /// Whatever is in the way, also a folder with the name of one of our files.
    @Test func foldersInPlaceOfOurFilesDoNotStopTheBackup() throws {
        try setUp()
        for name in [FileName.status, FileName.progress] {
            try scratch.write("text", to: "Application Support/\(name)/file")
        }
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
        #expect(try store.read(Status.self, from: FileName.status) != nil)
    }

    /// Without them, nobody knows what to back up. They are left as they are.
    @Test func unreadableSettingsAreAnError() throws {
        try setUp()
        try scratch.write("{", to: "Application Support/config.json")
        #expect(throws: UnreadableFile.self) { try job.run() }
        let file = store.folder.appending(path: FileName.config)
        #expect(try String(contentsOf: file, encoding: .utf8) == "{")
    }

    /// Everything else is backed up. The second folder is the source itself.
    @Test(arguments: ["source/a/b/refused", "refused"])
    func aRefusedFolderIsNamedAndTheRestIsBackedUp(path: String) throws {
        let repository = try setUp()
        try scratch.write("secret", to: path + "/file.txt")
        let refused = scratch.path(of: path)
        if path == "refused" {
            var changed = try configuration()
            changed.sources.append(refused)
            try save(changed)
        }
        #expect(chmod(refused, 0) == 0)
        defer { chmod(refused, 0o755) }
        guard case .incomplete(let missed) = try job.run().lastAttempt?.outcome else {
            Issue.record("expected incomplete")
            return
        }
        #expect(missed.map(\.path) == [refused])
        let listing = Lines()
        #expect(try repository.restic.run(["ls", "latest"], onLine: listing.add).code == 0)
        #expect(listing.all.contains(scratch.path(of: "source/one.txt")))
    }

    /// Files that were iCloud-only are evicted once restic is done with them. All others are left
    /// alone, also those in a folder that the scan could not look into.
    @Test func evictsOnlyWhatIsKnownToHaveBeenICloudOnly() throws {
        try setUp(exclusions: [try #require(Exclusion(rawValue: "skipped"))])
        try scratch.createICloudOnlyFile("source/cloud.txt")
        try scratch.createICloudOnlyFile("source/skipped")
        try scratch.write("inside", to: "source/folder/sub/inside.txt")
        try scratch.setICloudOnly("source/folder", true)

        let evicted = Mutex<Set<String>>([])
        var job = job
        job.iCloud = .standIn
        // Nothing has this flag, so every file looks as if it had just been downloaded.
        job.eviction.system = FileSystem(iCloudOnlyFlag: UInt32(UF_OPAQUE))
        job.eviction.evict = { url in _ = evicted.withLock { $0.insert(url.path) } }
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
        #expect(evicted.withLock { $0 } == [scratch.path(of: "source/cloud.txt")])
    }

    @Test func aFileThatTheUserDownloadedMeanwhileStays() throws {
        try setUp()
        try scratch.createICloudOnlyFile("source/cloud.txt")
        let evicted = Mutex<[String]>([])
        var job = job
        job.iCloud = .standIn
        job.eviction.system = FileSystem(iCloudOnlyFlag: UInt32(UF_OPAQUE))
        job.eviction.evict = { url in evicted.withLock { $0.append(url.path) } }
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
        #expect(evicted.withLock { $0.count } == 1)
        // Unchanged now, so restic does not read it.
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
        #expect(evicted.withLock { $0.count } == 1)
    }

    /// That it is saved before restic starts is tested in `theFloorIsSavedBeforeResticStarts`.
    @Test func theFloorForFreeSpaceStaysTheSameUntilThereIsASnapshot() throws {
        let repository = try setUp()
        // Nobody knows how much there is to download.
        try scratch.write("inside", to: "source/cloud/inside.txt")
        try scratch.setICloudOnly("source/cloud", true)
        try scratch.createSparseFile("source/big", gigabytes: 40)
        var job = job
        job.restic = try scratch.wrappedRestic("")
        job.iCloud = .standIn
        job.eviction.system = .standIn
        let outOfSpace = try #require(
            BackupWatch(now: .zero, floor: 1).reasonToStop(now: .zero, freeSpace: 0))

        // The disk fills up while restic is running.
        let isRunning = Mutex(false)
        job.freeSpace = { isRunning.withLock { $0 } ? 3_900_000_000 : 8_000_000_000 }
        let stopped = try job.run(onProgress: {
            if $0.counters != nil { isRunning.withLock { $0 = true } }
        })
        #expect(stopped.lastAttempt?.outcome == .failed(reason: outOfSpace))
        #expect(stopped.spaceFloor == 4_000_000_000)
        #expect(try scratch.calls(of: "backup") == 1)

        // Half of the space that is left now would be enough for a lower floor.
        job.freeSpace = { 3_900_000_000 }
        let refused = try job.run()
        #expect(refused.lastAttempt?.outcome == .failed(reason: outOfSpace))
        #expect(refused.spaceFloor == 4_000_000_000)
        #expect(try scratch.calls(of: "backup") == 1)
        #expect(try repository.snapshots().isEmpty)

        // An incomplete backup makes a snapshot too.
        try FileManager.default.removeItem(atPath: scratch.path(of: "source/big"))
        let locked = scratch.path(of: "source/one.txt")
        #expect(chmod(locked, 0) == 0)
        job.freeSpace = { 4_100_000_000 }
        let incomplete = try job.run()
        guard case .incomplete(let missed) = incomplete.lastAttempt?.outcome else {
            Issue.record("expected incomplete, got \(incomplete)")
            return
        }
        #expect(missed.map(\.path) == [locked])
        #expect(incomplete.spaceFloor == nil)

        // The next one works it out again.
        #expect(chmod(locked, 0o600) == 0)
        job.freeSpace = { 3_900_000_000 }
        let complete = try job.run()
        #expect(complete.lastAttempt?.outcome == .complete(vanished: []))
        #expect(complete.spaceFloor == nil)
    }

    /// With the option, restic overlooks changes. Without it, it downloads files again.
    @Test func theCtimeIsIgnoredOnlyWhileSomethingIsOnlyInICloud() throws {
        try setUp()
        try scratch.createICloudOnlyFile("source/cloud.txt")
        try scratch.write("inside", to: "source/folder/inside.txt")
        let arguments = scratch.path(of: "arguments")
        var job = job
        job.restic = try scratch.wrappedRestic(
            "if [ $command = backup ]; then printf '%s\\n' \"$@\" > '\(arguments)'; fi")
        job.iCloud = .standIn
        job.eviction.system = .standIn
        func ignoresCtime() throws -> Bool {
            #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
            let lines = try String(contentsOfFile: arguments, encoding: .utf8).split(
                separator: "\n")
            #expect(lines.contains("backup"))
            return lines.contains("--ignore-ctime")
        }
        #expect(try ignoresCtime())
        try scratch.setICloudOnly("source/cloud.txt", false)
        #expect(try !ignoresCtime())
        try scratch.setICloudOnly("source/folder", true)
        #expect(try ignoresCtime())
        try scratch.setICloudOnly("source/folder", false)
        #expect(try !ignoresCtime())
    }

    @Test func noticesAChangeThatKeepsSizeAndTime() throws {
        let repository = try setUp()
        _ = try job.run()
        let file = scratch.path(of: "source/one.txt")
        try overwriteKeepingTime(file, "two")
        _ = try job.run()
        let lines = Lines()
        _ = try repository.restic.run(["dump", "latest", file], onLine: lines.add)
        #expect(lines.all == ["two"])
    }

    @Test func refusesToBackUpTheBackup() throws {
        let repository = try setUp()
        var changed = try configuration()
        changed.sources = [scratch.url.path]
        try save(changed)
        #expect(
            try job.run().lastAttempt?.outcome
                == .failed(reason: BackupInsideSource(source: scratch.url.path).description))
        // restic does not understand this path, because the source is written differently.
        let resolved = String(repository.restic.repository.trimmingPrefix("local:"))
        try #require(resolved != scratch.path(of: "repo"))
        for useless in [resolved, scratch.path(of: "REPO"), scratch.path(of: "repo/data")] {
            changed.exclusions = [try #require(Exclusion(rawValue: useless))]
            try save(changed)
            #expect(
                try job.run().lastAttempt?.outcome
                    == .failed(reason: BackupInsideSource(source: scratch.url.path).description))
        }
        #expect(try repository.snapshots().isEmpty)
    }

    /// With "/" as source, restic finds the backup twice.
    @Test func aBackupInsideTheWholeDiskHasToBeLeftOutUnderBothPaths() throws {
        try setUp()
        let folder = scratch.url.appending(path: "repo")
        let paths = try [true, false].map {
            try Volumes.realPath(of: folder, hidingDataVolume: $0)
        }
        try #require(paths[0] != paths[1])
        var changed = try configuration()
        changed.sources = ["/"]
        for path in paths {
            changed.exclusions = [try #require(Exclusion(rawValue: path))]
            #expect(throws: BackupInsideSource(source: "/")) {
                try BackupJob.refuseToBackUpItself(folder.path, changed)
            }
        }
        changed.exclusions = try paths.map { try #require(Exclusion(rawValue: $0)) }
        try BackupJob.refuseToBackUpItself(folder.path, changed)
    }

    /// The setting can have an old spelling if the user has renamed the folder since.
    @Test func theNameOnTheDiskDecidesWhetherTheBackupIsLeftOut() throws {
        try setUp()
        var changed = try configuration()
        guard case .folder(var folder) = changed.destination,
            FileManager.default.fileExists(atPath: scratch.path(of: "REPO"))
        else { return }
        folder = try .init(
            volume: folder.volume, path: String(folder.path.dropLast("repo".count)) + "REPO")
        changed.destination = .folder(folder)
        changed.sources = [scratch.url.path]
        changed.exclusions = [try #require(Exclusion(rawValue: scratch.path(of: "REPO")))]
        try save(changed)
        #expect(
            try job.run().lastAttempt?.outcome
                == .failed(reason: BackupInsideSource(source: scratch.url.path).description))
        changed.exclusions = [try #require(Exclusion(rawValue: scratch.path(of: "repo")))]
        try save(changed)
        #expect(try job.run().lastSnapshot != nil)
    }

    @Test(arguments: [true, false])
    func aBackupInsideASourceIsFineIfItIsLeftOut(byPath: Bool) throws {
        let repository = try setUp()
        var changed = try configuration()
        changed.sources = [scratch.url.path]
        changed.exclusions = [
            try #require(Exclusion(rawValue: byPath ? scratch.path(of: "repo") : "repo"))
        ]
        try save(changed)
        // Not always complete, because our own files in the same folder change meanwhile.
        #expect(try job.run().lastSnapshot != nil)
        let listing = Lines()
        #expect(try repository.restic.run(["ls", "latest"], onLine: listing.add).code == 0)
        #expect(listing.all.contains(scratch.path(of: "source/one.txt")))
        #expect(!listing.all.contains { $0.hasPrefix(scratch.path(of: "repo")) })
    }

    /// Without the check, every later backup would be called complete.
    @Test func missingDataIsReportedAsDamage() throws {
        try setUp()
        try scratch.write(String(repeating: "content ", count: 10_000), to: "source/two.txt")
        let status = try job.run()
        #expect(status.nextTidyUp != nil && status.damage == nil)
        for pack in try scratch.dataFiles().keys {
            try FileManager.default.removeItem(atPath: scratch.path(of: "repo/data/" + pack))
        }

        try makeTidyUpDue()
        let damaged = try job.run()
        #expect(damaged.damage != nil)
        #expect(damaged.lastSnapshot != status.lastSnapshot)
        #expect(damaged.lastAttempt?.outcome == .incomplete(missed: []))
        #expect(damaged.lastComplete == status.lastComplete)
        // Also without a new check.
        #expect(try job.run().lastAttempt?.outcome == .incomplete(missed: []))
    }

    /// Without its cache, restic can neither list the others nor choose a parent.
    @Test(arguments: [0, 1])
    func aDamagedSnapshotDoesNotStopNewBackups(index: Int) throws {
        let repository = try setUp()
        try scratch.createICloudOnlyFile("source/cloud.txt")
        let read = Mutex(0)
        var job = job
        job.iCloud = .standIn
        job.eviction.system = FileSystem(iCloudOnlyFlag: UInt32(UF_OPAQUE))
        job.eviction.evict = { _ in read.withLock { $0 += 1 } }
        for _ in 1...2 { _ = try job.run() }
        let id = try repository.snapshots().sorted { $0.time < $1.time }[index].id
        let file = scratch.path(of: "repo/snapshots/\(id)")
        #expect(chmod(file, 0o600) == 0)
        try Data("junk".utf8).write(to: URL(filePath: file))
        try FileManager.default.removeItem(atPath: scratch.path(of: "cache"))
        let status = try job.run()
        #expect(status.lastSnapshot == status.lastAttempt?.start)
        // The intact one was the parent, so nothing was downloaded again.
        #expect(read.withLock { $0 } == 1)
        // The check is not left for the end of the week.
        #expect(status.damage != nil)
    }

    /// Sets up a backup to a disk of 20 MB.
    func setUpOnSmallDisk() throws -> TestDisk {
        let disk = try TestDisk(in: scratch.url)
        try disk.attach(at: scratch.url.appending(path: "repo"))
        try setUp()
        return disk
    }

    @Test func aFullBackupDiskIsNamedAndCleanedUp() throws {
        let disk = try setUpOnSmallDisk()
        _ = try job.run()
        try scratch.writeRandomFile("source/big", megabytes: 40)
        guard case .failed(let reason) = try job.run().lastAttempt?.outcome else {
            Issue.record("expected a failure")
            return
        }
        #expect(reason == FullDisk.backupDisk.explanation, "\(reason)")
        // The next backup fits again.
        try FileManager.default.removeItem(atPath: scratch.path(of: "source/big"))
        let status = try job.run()
        // This has failed on a busy Mac, for a reason that is not known yet.
        #expect(status.lastAttempt?.outcome == .complete(vanished: []), "\(status)")
        withExtendedLifetime(disk) {}
    }

    @Test func aDiskThatIsUnpluggedDuringTheBackupIsAFailure() throws {
        let disk = try setUpOnSmallDisk()
        try scratch.createSparseFile("source/big", gigabytes: 8)
        let isRunning = Mutex(false)
        let isUnplugged = Mutex(false)
        let box = Mutex(disk)
        let status = try job.run(
            onProgress: { if $0.counters != nil { isRunning.withLock { $0 = true } } },
            shouldStop: {
                guard isRunning.withLock({ $0 }) else { return nil }
                isUnplugged.withLock { done in
                    if !done { box.withLock { try? $0.detach() } }
                    done = true
                }
                return nil
            })
        #expect(isUnplugged.withLock { $0 })
        guard case .failed = status.lastAttempt?.outcome else {
            Issue.record("expected a failure, got \(status)")
            return
        }
        #expect(try job.run().lastAttempt?.outcome == .waitingForDisk)
    }

    /// A backup must not hang because macOS does not answer.
    @Test func goesOnWithoutEvictingIfThatHangs() throws {
        let paths = (0..<20).map { "file \($0)" }
        for path in paths { try scratch.createICloudOnlyFile(path) }
        var eviction = Eviction()
        eviction.system = FileSystem(iCloudOnlyFlag: UInt32(UF_OPAQUE))
        let end = DispatchSemaphore(value: 0)
        eviction.evict = { _ in
            end.wait()
            end.signal()
        }
        let queue = EvictionQueue(scan: try scratch.scan(), eviction: eviction, patience: 0.2)
        let start = Date.now
        for path in paths { queue.add(scratch.path(of: path)) }
        queue.finish()
        #expect(Date.now.timeIntervalSince(start) < 3)
        end.signal()
    }
}
