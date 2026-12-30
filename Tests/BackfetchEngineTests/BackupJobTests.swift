import BackfetchCore
import BackfetchTestSupport
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

/// Whole backups with the real restic and a folder as destination.
@Suite(.ownThreads)
struct BackupJobTests {
    let scratch: Scratch
    let root: JSONStore
    /// Of the only destination.
    let id = UUID()
    let secrets = InMemorySecretStore()
    let source: String

    init() throws {
        scratch = try Scratch()
        root = try JSONStore(folder: scratch.url.appending(path: "Application Support"))
        source = scratch.path(of: "source")
        try scratch.write("one", to: "source/one.txt")
        try secrets.add("test-password", for: SecretName.recoveryKey)
    }

    var saved: SavedSettings { SavedSettings(root: root) }
    /// The folder of the destination.
    var store: JSONStore { saved.store(of: id) }

    var job: BackupJob {
        BackupJob(
            installation: Installation(
                root: root, secrets: secrets, restic: scratch.restic().executable,
                cacheDirectory: scratch.url.appending(path: "cache"), home: source), id: id)
    }

    /// The app for the same settings, with a made-up launchd.
    func backend(restic: URL? = nil, launchd: FakeLaunchd? = nil) throws -> LiveBackend {
        var installation = job.installation
        installation.restic = restic ?? installation.restic
        return LiveBackend(
            installation: installation,
            launchJobs: try (launchd ?? FakeLaunchd(in: scratch)).jobs, confirmOwner: {})
    }

    /// Does what setup will do, and returns the repository.
    @discardableResult
    func setUp(exclusions: [Exclusion] = []) throws -> Repository {
        try scratch.createQuickRepository()
        let destination = Destination.folder(
            try Volumes.destination(for: scratch.url.appending(path: "repo")))
        let connection = Connection(
            store: root, secrets: secrets, restic: job.installation.restic,
            cacheDirectory: job.installation.cacheDirectory)
        let repository = Repository(
            restic: try #require(
                try connection.runner(for: destination, password: "test-password")))
        try save(
            Configuration(
                destination: destination, repositoryID: try repository.open(),
                host: try ThisMac.id(),
                sources: [source], exclusions: exclusions))
        _ = try saved.createStore(of: id)
        return repository
    }

    func save(_ configuration: Configuration) throws {
        try saved.save(only: configuration, id: id)
    }

    func configuration() throws -> Configuration {
        try saved.configuration(of: id)
    }

    func changeStatus(_ change: (inout Status) -> Void) throws {
        var status = try store.read(Status.self, from: FileName.status) ?? Status()
        change(&status)
        try store.write(status, to: FileName.status)
    }

    /// As if the last check had been a week ago.
    func makeTidyUpDue() throws {
        try changeStatus { $0.planTidyUp(now: .now - 8 * 24 * 60 * 60, inDays: 7) }
    }

    /// For example because this Mac is full. The result cannot be saved then either, but the files are safe. Without
    /// its label, the snapshot would stay for good, and there would be one more every hour.
    @Test func aStatusThatCannotBeSavedDoesNotStopTheBackup() throws {
        let repository = try setUp()
        var job = job
        job.installation.restic = try scratch.wrappedRestic("")
        let folder = store.folder.path
        defer { chmod(folder, 0o700) }
        #expect(throws: (any Error).self) {
            try job.run(onProgress: { if $0.phase == .preparing { chmod(folder, 0o500) } })
        }
        #expect(try repository.snapshots().map(\.tags) == [["backfetch", "complete"]])
        // Nothing is removed as long as the result of the check cannot be saved.
        #expect(try scratch.calls(of: "check") == 1 && scratch.calls(of: "forget") == 0)
    }

    /// What the log says, without the times.
    func logged() throws -> [String] {
        try String(contentsOf: job.installation.log.url, encoding: .utf8)
            .split(separator: "\n").dropFirst().map { line in
                String(line[(line.firstRange(of: ": ")?.upperBound ?? line.startIndex)...])
            }
    }

    @Test func theLogSaysWhatHappenedButNoNames() throws {
        try setUp()
        try scratch.write("x", to: "source/private name.txt")
        let refused = source + "/private name.txt"
        #expect(chmod(refused, 0) == 0)
        _ = try job.run()
        // The next check is not due yet.
        #expect(chmod(refused, 0o600) == 0)
        _ = try job.run(isOnHotspot: { false })
        try FileManager.default.removeItem(at: scratch.url.appending(path: "repo/config"))
        _ = try job.run()

        let lines = try logged()
        let versions = "Backfetch development version, macOS "
        #expect(lines.count == 10, "\(lines)")
        guard lines.count == 10 else { return }
        #expect(lines[0].hasPrefix("Backup started, asked for by the user. \(versions)"))
        #expect(
            lines[1...5] == [
                "Backup ended: incomplete. Files or folders missed: 1.", "Check started.",
                "Check ended: no damage found.", "Clean-up started.", "Clean-up ended.",
            ])
        #expect(lines[6].hasPrefix("Backup started, automatic. \(versions)"))
        #expect(lines[7] == "Backup ended: complete.")
        #expect(
            lines[9] == "Backup ended: failed. There are no backups at this place any more.")

        let text = try String(contentsOf: job.installation.log.url, encoding: .utf8)
        for name in ["private name", source, scratch.url.path, "test-password", "repo"] {
            #expect(!text.contains(name), "\(name) in \(text)")
        }
    }

    @Test func withoutALogTheBackupIsMadeAllTheSame() throws {
        try setUp()
        try FileManager.default.createDirectory(
            at: job.installation.log.url, withIntermediateDirectories: false)
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
    }

    /// If only the app noticed, a backup that is cut off again and again would be news each time: the start of the next one
    /// would hide the one before.
    @Test func theNextBackupTakesNoteOfOneThatWasCutOff() throws {
        try setUp()
        var job = job
        let first = Date.now - 7200
        job.now = { first }
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
        try changeStatus { $0.beginTurn(at: first + 3600) }
        job.now = { first + 7000 }
        let store = store
        let seen = Mutex<Status?>(nil)
        let status = try job.run(onProgress: {
            if $0.phase == .backingUp {
                let now = try? store.read(Status.self, from: FileName.status)
                seen.withLock { $0 = $0 ?? now }
            }
        })
        let before = seen.withLock { $0?.lastAttempt }
        #expect(before?.outcome == .stopped && before?.start == first + 3600)
        #expect(status.lastAttempt?.outcome == .complete(vanished: []))
    }

    @Test func aCompleteBackupIsLabelledAndRemembered() throws {
        let repository = try setUp()
        let status = try job.run()
        #expect(status.lastAttempt?.outcome == .complete(vanished: []))
        #expect(status.lastComplete != nil)
        #expect(status.nextTidyUp != nil && status.tidyUpProblem == nil)
        #expect(try store.read(Status.self, from: FileName.status) == status)
        #expect(try repository.snapshots().map(\.tags) == [["backfetch", "complete"]])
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
        #expect(try repository.snapshots().map(\.tags) == [["backfetch", "incomplete"]])

        #expect(chmod(locked, 0o600) == 0)
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
    }

    /// The files are missing in the backup, but nobody has deleted them. Called complete, it could replace the last
    /// backup that has them.
    @Test(
        arguments: [("folder", 0), ("folder", 0o444), ("folder/file.txt", 0)] as [(String, mode_t)])
    func whatWasRefusedAndThenRenamedIsNotCalledDeleted(name: String, mode: mode_t) throws {
        let repository = try setUp()
        try scratch.write("text", to: "source/folder/file.txt")
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))

        let refused = scratch.path(of: "source/" + name)
        #expect(chmod(refused, mode) == 0)
        defer { for path in [refused, refused + "-renamed"] { chmod(path, 0o700) } }
        // restic does not open an unchanged file again.
        #expect(utimes(refused, nil) == 0)
        var job = job
        job.installation.restic = try scratch.wrappedRestic(
            """
            if [ $command = backup ]; then
              '\(scratch.restic().executable.path)' "$@"
              code=$?
              mv '\(refused)' '\(refused)-renamed'
              exit $code
            fi
            """)
        let outcome = try job.run().lastAttempt?.outcome
        #expect(!FileManager.default.fileExists(atPath: refused))
        guard case .incomplete(let missed) = outcome else {
            Issue.record("expected incomplete, got \(String(describing: outcome))")
            return
        }
        // If a folder can only be listed, restic names each file in it.
        #expect(missed.map(\.path) == [mode == 0 ? refused : refused + "/file.txt"])
        #expect(
            try repository.snapshots().sorted { $0.time < $1.time }.map(\.tags)
                == [["backfetch", "complete"], ["backfetch", "incomplete"]])
    }

    /// restic counts the files far ahead of the backup itself, which then finds nothing there and says nothing.
    @Test(arguments: [false, true])
    func whatWasRefusedWhileCountingAndThenMovedIsMissing(isReplacedByAFile: Bool) throws {
        let repository = try setUp()
        try scratch.write("text", to: "source/folder/file.txt")
        let folder = scratch.path(of: "source/folder")
        let refused = folder + "/file.txt"
        var job = job
        job.installation.restic = try scratch.wrappedRestic(
            """
            if [ $command = backup ]; then
              echo '{"message_type":"error","error":{"message":"lstat \(refused): permission denied"},\
            "during":"scan","item":"\(refused)"}' >&2
              mv '\(folder)' '\(folder)-renamed'
              \(isReplacedByAFile ? "touch '\(folder)'" : "")
            fi
            """)
        #expect(
            try job.run().lastAttempt?.outcome
                == .incomplete(missed: [
                    .init(path: refused, reason: "lstat \(refused): permission denied")
                ]))
        #expect(try repository.snapshots().map(\.tags) == [["backfetch", "incomplete"]])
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
        job.installation.restic = try scratch.wrappedRestic("")
        #expect(throws: NotSetUp.self) { try job.run() }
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
        #expect(
            outcome?.withoutDetails
                == .failed(reason: ReadOnlyDestination(isForbidden: true).description))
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
        #expect(status.lastAttempt?.outcome == .stopped)
        #expect(try repository.snapshots().isEmpty)
        #expect(try repository.output(["check", "--read-data"]).exit.code == 0)
    }

    @Test func withoutSetupItSaysSo() throws {
        #expect(throws: NotSetUp.self) { try job.run() }
    }

    /// Backups must go on, and what the file contained may help to find out what happened.
    @Test func anUnreadableStatusIsPutAsideAndTheBackupGoesOn() throws {
        try setUp()
        try Data("{ not a status".utf8).write(to: store.folder.appending(path: FileName.status))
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

    /// For example a status from another version. The check at once after that may not be able to finish.
    @Test func knownDamageIsNotForgottenWithAnUnreadableStatus() throws {
        try setUp()
        try Data(#"{"lastAttempt":{"new":1},"damage":"pack x does not exist"}"#.utf8)
            .write(to: store.folder.appending(path: FileName.status))
        var job = job
        job.installation.restic = try scratch.wrappedRestic("[ $command != check ] || exit 1")
        let status = try job.run()
        #expect(status.lastAttempt?.outcome == .incomplete(missed: []))
        #expect(status.damage == "pack x does not exist" && status.lastComplete == nil)
        #expect(try scratch.calls(of: "forget") == 0)
    }

    /// Whatever is in the way, also a folder with the name of one of our files.
    @Test func foldersInPlaceOfOurFilesDoNotStopTheBackup() throws {
        try setUp()
        for name in [FileName.status, FileName.progress] {
            let folder = store.folder.appending(path: name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try Data("text".utf8).write(to: folder.appending(path: "file"))
        }
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
        #expect(try store.read(Status.self, from: FileName.status) != nil)
    }

    /// Without them, nobody knows what to back up. They are left as they are.
    @Test func unreadableSettingsAreAnError() throws {
        try setUp()
        try scratch.write("{", to: "Application Support/config.json")
        #expect(throws: DamagedSettings()) { try job.run() }
        let file = root.folder.appending(path: FileName.config)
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
        try setUp(exclusions: [
            try #require(Exclusion(rawValue: scratch.path(of: "source/skipped")))
        ])
        try scratch.createICloudOnlyFile("source/cloud.txt")
        try scratch.createICloudOnlyFile("source/skipped")
        try scratch.write("inside", to: "source/folder/sub/inside.txt")
        try scratch.setICloudOnly("source/folder", true)

        let evicted = Mutex<Set<String>>([])
        var job = job
        job.iCloud = .standIn
        job.eviction = .standIn { url in _ = evicted.withLock { $0.insert(url.path) } }
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
        #expect(evicted.withLock { $0 } == [scratch.path(of: "source/cloud.txt")])
    }

    @Test func aFileThatTheUserDownloadedMeanwhileStays() throws {
        try setUp()
        try scratch.createICloudOnlyFile("source/cloud.txt")
        let evicted = Mutex<[String]>([])
        var job = job
        job.iCloud = .standIn
        job.eviction = .standIn { url in evicted.withLock { $0.append(url.path) } }
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
        #expect(evicted.withLock { $0.count } == 1)
        // Unchanged now, so restic does not read it.
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
        #expect(evicted.withLock { $0.count } == 1)
    }

    @Test func aBackupThatDownloadsStopsWhileThisMacIsNearlyFull() throws {
        let repository = try setUp()
        // Nobody knows how much there is to download.
        try scratch.write("inside", to: "source/cloud/inside.txt")
        try scratch.setICloudOnly("source/cloud", true)
        try scratch.createSparseFile("source/big", gigabytes: 40)
        var job = job
        job.installation.restic = try scratch.wrappedRestic("")
        job.iCloud = .standIn
        job.eviction.system = .standIn
        let outOfSpace = try #require(
            BackupWatch(now: .zero, isDownloading: true).reasonToStop(now: .zero, freeSpace: 0))

        // The disk fills up while restic is running.
        let isRunning = Mutex(false)
        job.freeSpace = { BackupWatch.floor - (isRunning.withLock { $0 } ? 1 : 0) }
        let stopped = try job.run(onProgress: {
            if $0.counters != nil { isRunning.withLock { $0 = true } }
        })
        #expect(stopped.lastAttempt?.outcome == .failed(reason: outOfSpace))
        #expect(try scratch.calls(of: "backup") == 1)

        // Now it is not even started.
        #expect(try job.run().lastAttempt?.outcome == .failed(reason: outOfSpace))
        #expect(try scratch.calls(of: "backup") == 1)
        #expect(try repository.snapshots().isEmpty)

        // A stop right after that does not hide it.
        let isStopped = Mutex(false)
        job.freeSpace = {
            isStopped.withLock { $0 = true }
            return 0
        }
        let outcome = try job.run(shouldStop: {
            isStopped.withLock { $0 } ? "You stopped it." : nil
        }).lastAttempt?.outcome
        #expect(outcome == .failed(reason: outOfSpace))

        try FileManager.default.removeItem(atPath: scratch.path(of: "source/big"))
        job.freeSpace = { BackupWatch.floor }
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
    }

    /// With the option, restic overlooks changes. Without it, it downloads files again.
    @Test func theCtimeIsIgnoredOnlyWhileSomethingIsOnlyInICloud() throws {
        try setUp()
        try scratch.createICloudOnlyFile("source/cloud.txt")
        try scratch.write("inside", to: "source/folder/inside.txt")
        let arguments = scratch.path(of: "arguments")
        var job = job
        job.installation.restic = try scratch.wrappedRestic(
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
        let lines = try logged()
        #expect(lines.contains("Check ended with a problem. The backups are damaged."))
        #expect(
            lines.last
                == "Backup ended: counts as incomplete, because it may need damaged data.")
    }

    /// Without its cache, restic can neither list the others nor choose a parent.
    @Test(arguments: [0, 1])
    func aDamagedSnapshotDoesNotStopNewBackups(index: Int) throws {
        let repository = try setUp()
        try scratch.createICloudOnlyFile("source/cloud.txt")
        let read = Mutex(0)
        var job = job
        job.iCloud = .standIn
        job.eviction = .standIn { _ in read.withLock { $0 += 1 } }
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
        guard case .failed(let reason, _) = try job.run().lastAttempt?.outcome else {
            Issue.record("expected a failure")
            return
        }
        #expect(reason == FullDisk.backupDisk.explanation, "\(reason)")
        // The next backup fits again.
        try FileManager.default.removeItem(atPath: scratch.path(of: "source/big"))
        let status = try job.run()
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
        // And not what restic says about one of its files.
        let reason =
            "The backup disk was disconnected before Backfetch was finished. The backups made before are still there. "
            + "Connect it again, and the next backup starts by itself.\n\nIf you did not disconnect it, check the cable."
        #expect(status.lastAttempt?.outcome.withoutDetails == .failed(reason: reason))
        #expect(try job.run().lastAttempt?.outcome == .waitingForDisk)
        #expect(
            try logged().dropFirst() == [
                "Backup ended: failed. The backup disk was disconnected.",
                "No backup: the disk is not connected.",
            ])
    }

    /// A backup must not hang because macOS does not answer.
    @Test func goesOnWithoutEvictingIfThatHangs() throws {
        let paths = (0..<20).map { "file \($0)" }
        for path in paths { try scratch.createICloudOnlyFile(path) }
        let end = DispatchSemaphore(value: 0)
        let eviction = Eviction.standIn { _ in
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
