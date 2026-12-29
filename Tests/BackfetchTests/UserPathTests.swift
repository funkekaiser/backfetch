import BackfetchCore
import Foundation
import Testing

@testable import Backfetch
@testable import BackfetchEngine

/// What a user meets one after the other, through the windows, with the real program and a disk in memory as the backup
/// disk.
@MainActor
struct UserPathTests {
    private let program: RealProgram
    private let backend: LiveBackend
    private let mac: TestMac
    private let app: AppModel
    private var home: URL { program.folder.appending(path: "home") }

    init() async throws {
        program = try RealProgram(isSetUp: false)
        backend = try program.backend()
        mac = TestMac(home: program.folder.appending(path: "home").path)
        app = AppModel(backend: backend, mac: mac)
        // Takes seconds, and the other tests need this thread too.
        try await Task.detached { [program] in try program.createDisk() }.value
        for name in ["Documents/a.txt", "Library/Mobile Documents/com~apple~CloudDocs/Film.mov"] {
            try program.write(name, to: "../home/\(name)")
        }
        mac.folder = program.disk
    }

    /// From the first page to the end. Returns the recovery key, as on the printed sheet.
    ///
    /// - Parameter onSmallDisk: what the user does if the disk looks too small. Otherwise it must not.
    private func setUp(
        folderName: String = "Backfetch", onSmallDisk: ((SetupModel) async throws -> Void)? = nil
    ) async throws -> RecoveryKey {
        let setup = SetupModel(
            backend: backend, mac: mac,
            onFinish: {
                await app.added($0.id, jobProblem: $0.jobProblem)
                app.stopWatching()
            })
        setup.pickFolder()
        setup.folderName = folderName
        for _ in 0..<2 { await setup.next() }
        // All of them can be opened, so this goes on to the sheet.
        await setup.askForFolders()
        if let onSmallDisk {
            #expect(setup.step == .space && setup.isDiskTooSmall)
            try await onSmallDisk(setup)
            await setup.next()
        }
        let key = try #require(setup.sheet, "\(setup.problem ?? "")").key
        await setup.next()
        let groups = key.text.split(separator: "-").map(String.init)
        for number in setup.groups { setup.typed[number] = groups[number - 1] }
        await setup.next()
        try #require(setup.step == .done && setup.problem == nil, "\(setup.problem ?? "")")
        try await waitForJob()
        return key
    }

    private func waitForJob() async throws {
        try await program.waitForJob()
        await app.refresh()
    }

    private func backUp() async throws {
        let last = try program.status()?.lastAttempt?.start
        await app.backUpNow()
        #expect(app.one.problem == nil)
        try await program.wait { try program.status()?.lastAttempt?.start != last }
        try await waitForJob()
    }

    @Test func aFolderIsRefusedAndThenLeftOut() async throws {
        let refused = home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs").path
        #expect(chmod(refused, 0) == 0)
        defer { chmod(refused, 0o700) }
        let setup = SetupModel(backend: backend, mac: mac)
        setup.pickFolder()
        for _ in 0..<2 { await setup.next() }
        await setup.askForFolders()
        #expect(setup.blocked.map { setup.short($0.path) } == ["iCloud Drive"])
        #expect(!setup.canContinue)
        setup.cancel()

        // Allowed during setup and refused later.
        chmod(refused, 0o700)
        _ = try await setUp()
        #expect(app.title == "Backed up" && mac.notices.isEmpty)
        chmod(refused, 0)
        try await backUp()
        #expect(app.title == "Needs your attention" && app.one.hasMissedFiles)
        #expect(mac.notices.map(\.title) == ["Your backup is incomplete"])
        guard case .incomplete(let missed) = app.one.state.status?.lastAttempt?.outcome else {
            Issue.record("\(app.text)")
            return
        }
        #expect(missed.map { mac.short($0.path) } == ["iCloud Drive"])

        let settings = SettingsModel(backend: backend, mac: mac)
        await settings.load()
        await settings.leaveOut(paths: missed.map(\.path))
        #expect(settings.problem == nil)
        try await backUp()
        #expect(app.title == "Backed up" && !app.needsAttention)
    }

    /// The disk has 40 MB.
    private func writeFilm() throws {
        let random = try #require(FileHandle(forReadingAtPath: "/dev/urandom"))
        let folder = home.appending(path: "Movies")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try #require(try random.read(upToCount: 60_000_000))
            .write(to: folder.appending(path: "Film.mov"))
    }

    @Test func theDiskIsTooSmallAndAFolderIsLeftOut() async throws {
        try writeFilm()
        let movies = home.appending(path: "Movies").path
        _ = try await setUp { setup in
            #expect(setup.largestFolders.first?.path == movies)
            await setup.leaveOut(paths: [movies])
            #expect(setup.step == .space && setup.isDiskLargeEnough && setup.problem == nil)
        }
        #expect(app.title == "Backed up" && !app.needsAttention)
        #expect(app.settings?.selection?.leftOut == [movies])
        let snapshot = try #require(try await app.one.backend.snapshots().first)
        let names = try await app.one.backend.files(in: snapshot.id, folder: home.path)
            .map { ($0.path as NSString).lastPathComponent }
        #expect(names.contains("Documents") && !names.contains("Movies"))
    }

    /// As the page says: the backup fails, and Backfetch tells the user.
    @Test func theDiskIsTooSmallAndSetupGoesOnAllTheSame() async throws {
        try writeFilm()
        _ = try await setUp { setup in #expect(setup.canContinue) }
        #expect(app.needsAttention && app.text.contains("The backup disk is full"), "\(app.text)")
        #expect(try await app.one.backend.snapshots().isEmpty)
    }

    @Test func aBackupIsStoppedAndTheNextOneWorks() async throws {
        _ = try await setUp()
        let slow = home.appending(path: "slow").path
        try #require(FileManager.default.createFile(atPath: slow, contents: nil))
        try #require(truncate(slow, 400_000_000_000) == 0)
        await app.backUpNow()
        try await program.wait {
            try program.store().read(BackupProgress.self, from: FileName.progress)?.counters != nil
        }
        await app.refresh()
        #expect(app.title == "Backing up" && !app.text.contains("Backing up"))
        await app.one.stop()
        try await waitForJob()
        #expect(app.canBackUp && app.title == "Stopped" && !app.needsAttention)
        #expect(mac.notices.isEmpty)
        try FileManager.default.removeItem(atPath: slow)
        try await backUp()
        #expect(app.title == "Backed up" && !app.needsAttention)
    }

    @Test func theDiskIsMissingAndThenItsFolder() async throws {
        _ = try await setUp()
        try program.detachDisk()
        try await backUp()
        #expect(app.title == "Waiting for the backup disk" && !app.needsAttention)
        app.restore.open(app.destinations)
        let missing = try #require(app.restore.model)
        await missing.load()
        #expect(missing.problem == Explanation(DestinationNotConnected()))
        #expect(missing.snapshots == nil)
        app.restore.close()

        try program.attachDisk()
        // As launchd does then. The last backup is only seconds old, and nobody has asked for another one.
        try backend.launchJobs.start(program.id())
        try await waitForJob()
        #expect(app.title == "Backed up")
        try await backUp()
        #expect(app.title == "Backed up")
        app.restore.open(app.destinations)
        let restore = try #require(app.restore.model)
        await restore.load()
        #expect(restore.snapshots?.count == 3 && restore.problem == nil)

        let folder = program.disk.appending(path: "Backfetch")
        try FileManager.default.moveItem(at: folder, to: program.disk.appending(path: "old"))
        try await backUp()
        #expect(app.title == "Needs your attention" && app.text.contains("The last backup failed"))
        #expect(app.text.contains("does not find your backups in their place"))
        #expect(mac.notices.map(\.title) == ["Your backup failed"])
        // No new backup was begun in its place.
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        try FileManager.default.moveItem(at: program.disk.appending(path: "old"), to: folder)
        try await backUp()
        #expect(app.title == "Backed up")
    }

    @Test func anUnreadableStatusGoesAwayWithTheNextBackup() async throws {
        _ = try await setUp()
        try Data("damaged".utf8).write(to: program.store().folder.appending(path: FileName.status))
        await app.refresh()
        #expect(app.needsAttention && !app.needsSetup && app.canBackUp)
        await app.backUpNow()
        try await program.wait { (try? program.status()?.lastAttempt) != nil }
        try await waitForJob()
        #expect(app.title == "Backed up" && app.one.problem == nil && !app.needsAttention)
    }

    /// As after an update, when macOS no longer lets the app read it.
    @Test func theKeyIsLostAndEnteredAgain() async throws {
        let key = try await setUp()
        try backend.secrets.remove(SecretName.recoveryKey)
        try await backUp()
        #expect(app.needsAttention && app.text.contains("no longer in the keychain"))
        let settings = SettingsModel(backend: backend, mac: mac)
        await settings.load()
        settings.isEnteringKey = true
        settings.typedKey = key.text
        let last = try program.status()?.lastAttempt?.start
        await settings.saveKey(for: app)
        #expect(settings.problem == nil && app.one.problem == nil)
        // Nobody has asked for it.
        try await program.wait { try program.status()?.lastAttempt?.start != last }
        try await waitForJob()
        #expect(app.title == "Backed up" && !app.needsAttention)
    }

    @Test func theAppWasMoved() async throws {
        _ = try await setUp()
        var moved = backend
        let place = program.folder.appending(path: "Applications/Backfetch.app")
        try FileManager.default.createDirectory(
            at: place.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(
            at: program.folder.appending(path: "Backfetch.app"), to: place)
        // Still open, from the old place.
        await app.repairJobs()
        #expect(app.text.hasPrefix(LaunchProblem.moved.description) && app.needsAttention)
        #expect(mac.notices.count == 1)

        moved.launchJobs.program = place.appending(path: "Contents/MacOS/Backfetch")
        var uptime: TimeInterval = 0
        let app = AppModel(
            backend: moved, mac: mac, uptime: { uptime })
        let plist = try backend.launchJobs.folder.appending(
            path: "app.backfetch.job.\(program.id().uuidString).plist")
        func isRepaired() throws -> Bool {
            try String(contentsOf: plist, encoding: .utf8).contains(place.path)
        }
        // Opened again while a backup runs, which must not be ended.
        try await BackupLock.held(in: program.store()) {
            await app.repairJobs()
            let isDone = try isRepaired()
            #expect(!isDone)
        }
        // It is made up for later, without opening the app again.
        uptime = 60 * 60
        app.watch()
        for _ in 0..<3000 where try !isRepaired() {
            try await Task.sleep(for: .milliseconds(20))
        }
        app.stopWatching()
        #expect(try isRepaired())
        #expect(!app.needsAttention)
    }

    /// Adds another disk as the windows do. Returns the setup, at its end.
    private func add(_ disk: URL, folderName: String, key: RecoveryKey) async throws -> SetupModel {
        let setup = SetupModel(
            backend: backend, mac: mac, current: app.settings,
            onFinish: {
                await app.added($0.id, jobProblem: $0.jobProblem)
                app.stopWatching()
            })
        mac.folder = disk
        setup.pickFolder()
        setup.folderName = folderName
        await setup.next()
        guard setup.step == .sheet else { return setup }
        #expect(setup.sheet?.key == key)
        #expect(setup.steps == [.destination, .space, .sheet, .check, .done])
        await setup.next()
        let groups = key.text.split(separator: "-").map(String.init)
        for number in setup.groups { setup.typed[number] = groups[number - 1] }
        await setup.next()
        #expect(setup.step == .done && setup.problem == nil, "\(setup.problem ?? "")")
        return setup
    }

    @Test func destinationsAreAddedAndEveryOneCanBeRemoved() async throws {
        let key = try await setUp()
        try await Task.detached { [program] in
            for number in 2...3 { try program.createDisk(number) }
        }.value
        // The disk that is in the list already.
        let refused = try await add(program.disk, folderName: "Other", key: key)
        #expect(refused.step == .destination && refused.problem != nil)
        for number in 2...3 {
            _ = try await add(program.disk(number), folderName: "Other", key: key)
            try await program.waitForJob(number - 1)
        }
        await app.refresh()
        #expect(app.destinations.map(\.name) == ["Test", "Disk 2", "Disk 3"])
        #expect(app.title == "Backed up" && app.destinations.allSatisfy(\.isBackedUp))

        // One disk away does not concern the others, and one click backs up to all.
        try program.detachDisk()
        let before = try (0..<3).map { try program.status($0)?.lastAttempt?.start }
        await app.backUpNow()
        try await program.wait {
            try (0..<3).allSatisfy {
                try program.status($0)?.lastAttempt?.start != before[$0]
            }
        }
        for index in 0..<3 { try await program.waitForJob(index) }
        await app.refresh()
        #expect(app.title == "Waiting for “Test”" && !app.needsAttention)
        #expect(app.destinations.map(\.isBackedUp) == [false, true, true])
        try program.attachDisk()

        // Each has its own backups, also the third one.
        app.restore.open(app.destinations)
        #expect(app.restore.model == nil)
        app.restore.choose(app.destinations[2])
        let restore = try #require(app.restore.model)
        await restore.load()
        #expect(restore.snapshots?.count == 2 && restore.problem == nil)
        app.restore.close()

        // The oldest first, then all others.
        for name in ["Test", "Disk 2", "Disk 3"] {
            let removed = app.one
            #expect(removed.name == name)
            await app.remove(removed)
            #expect(removed.problem == nil && !app.destinations.contains { $0 === removed })
            let plist = backend.launchJobs.folder.appending(
                path: "app.backfetch.job.\(removed.id.uuidString).plist")
            #expect(!FileManager.default.fileExists(atPath: plist.path))
        }
        #expect(app.isEmpty && !app.needsSetup && mac.notices.isEmpty)
        // What was stored there stays, and the sheet still opens it.
        for old in [
            program.disk.appending(path: "Backfetch"), program.disk(2).appending(path: "Other"),
            program.disk(3).appending(path: "Other"),
        ] {
            #expect(
                try await !backend.openExisting(.folder(old), key: key).snapshots().isEmpty)
        }

        // Again with the same key and without the questions about the files, in a new folder.
        _ = try await add(program.disk, folderName: "Again", key: key)
        try await waitForJob()
        #expect(app.title == "Backed up" && app.one.name == "Test")
    }

    /// Takes no space on the disk but minutes to read.
    private func createSlowFile() throws {
        let slow = home.appending(path: "slow").path
        try #require(FileManager.default.createFile(atPath: slow, contents: nil))
        try #require(truncate(slow, 400_000_000_000) == 0)
    }

    private func removeSlowFile() throws {
        try FileManager.default.removeItem(at: home.appending(path: "slow"))
    }

    private func waitUntilFilesAreRead(_ index: Int) async throws {
        try await program.wait {
            try program.isBackupRunning(index)
                && (try? program.store(index).read(
                    BackupProgress.self, from: FileName.progress))?.counters != nil
        }
    }

    /// Restores the newest backup and compares it with the files on the Mac.
    private func expectRestoreIsWhole(_ name: String) async throws {
        let restore = try #require(app.restore.model)
        await restore.load()
        let snapshot = try #require(restore.snapshot, "\(restore.problem ?? "")")
        let target = program.folder.appending(path: "restored \(name)")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        await restore.restore(restore.toRestore, from: snapshot, into: target)
        guard case .done(.complete, let restored) = restore.work else {
            Issue.record("\(name): \(restore.work)")
            return
        }
        #expect(
            FileManager.default.contentsEqual(
                atPath: home.path, andPath: restored.path + home.path), "\(name)")
        app.restore.close()
    }

    /// From the first backups to three disks, over all that comes in between, to a restore from each.
    @Test func threeDisksWithAStopAndOnePulledOut() async throws {
        for number in 0..<200 {
            try program.write("note \(number)", to: "../home/Documents/Notes/\(number).txt")
        }
        let key = try await setUp()
        try await Task.detached { [program] in
            for number in 2...3 { try program.createDisk(number) }
        }.value

        // The first backups to the two others wait while the first disk has its turn.
        try createSlowFile()
        await app.backUpNow()
        try await waitUntilFilesAreRead(0)
        for number in 2...3 { _ = try await add(program.disk(number), folderName: "B", key: key) }
        try await program.wait {
            (1...2).allSatisfy { index in
                let progress = try? program.store(index).read(
                    BackupProgress.self, from: FileName.progress)
                return progress?.phase == .waiting
            }
        }
        await app.refresh()
        #expect(app.title == "Backing up to “Test”" && !app.needsAttention)
        #expect(app.destinations[1...].allSatisfy { $0.title == "Waiting for its turn" })

        // One is stopped while it waits. Nothing was tried, so nothing is wrong.
        await app.destinations[2].stop()
        try await program.waitForJob(2)
        await app.refresh()
        #expect(app.destinations[2].title == "Stopped" && !app.needsAttention)
        #expect(try program.status(2) == nil && mac.notices.isEmpty)

        // The one that still waits goes on by itself.
        try removeSlowFile()
        await app.destinations[0].stop()
        try await program.waitForJob(0)
        try await program.waitForJob(1)
        await app.refresh()
        #expect(app.destinations[1].isBackedUp && mac.notices.isEmpty)

        // Its disk is pulled out in the middle of the next one. Only that one fails.
        try createSlowFile()
        await app.destinations[1].backUpNow()
        try await waitUntilFilesAreRead(1)
        try program.detachDisk(2)
        // Now restic gets to its end and wants to write.
        try #require(truncate(home.appending(path: "slow").path, 1) == 0)
        try await program.waitForJob(1)
        await app.refresh()
        #expect(app.destinations.map(\.needsAttention) == [false, true, false])
        #expect(app.destinations[1].text.contains("disconnected before Backfetch was finished"))
        #expect(mac.notices.map(\.destination) == [app.destinations[1].id])
        try removeSlowFile()
        try FileManager.default.removeItem(at: home.appending(path: "Documents/Notes/7.txt"))
        try program.attachDisk(2)

        for index in 0..<3 {
            let last = try program.status(index)?.lastAttempt?.start
            await app.destinations[index].backUpNow()
            try await program.wait { try program.status(index)?.lastAttempt?.start != last }
            try await program.waitForJob(index)
        }
        await app.refresh()
        #expect(app.title == "Backed up" && app.destinations.allSatisfy(\.isBackedUp))

        // The oldest is removed. Its backups can still be opened with the sheet.
        await app.remove(app.destinations[0])
        #expect(app.destinations.map(\.name) == ["Disk 2", "Disk 3"] && !app.needsAttention)
        for destination in app.destinations {
            app.restore.open(app.destinations)
            #expect(app.restore.model == nil)
            app.restore.choose(destination)
            try await expectRestoreIsWhole(destination.name)
        }
        let old = program.disk.appending(path: "Backfetch")
        app.restore.open(try await backend.openExisting(.folder(old), key: key))
        try await expectRestoreIsWhole("Test")
    }

    @Test func damagedSettingsAreReplacedAndTheOldBackupsAreRestored() async throws {
        let key = try await setUp()
        try Data("damaged".utf8).write(
            to: program.root.folder.appending(path: FileName.config))
        await app.repairJobs()
        #expect(app.needsSetup && app.needsAttention)
        #expect(app.text == DamagedSettings().description && mac.notices.count == 1)

        let old = program.disk.appending(path: "Backfetch", directoryHint: .isDirectory)
        let setup = SetupModel(backend: backend, mac: mac, onOpen: { app.restore.open($0) })
        setup.chooseExisting(true)
        setup.pickFolder()
        setup.typedKey = key.text
        await setup.next()
        // This is the disk, and the backup is in a folder on it.
        #expect(setup.problem?.words.contains("no backup in this location") == true)
        mac.folder = old
        setup.pickFolder()
        setup.typedKey = RecoveryKey.random().text
        await setup.next()
        #expect(setup.problem != nil && !app.canOpenRestore)
        setup.typedKey = key.text
        await setup.next()
        #expect(setup.problem == nil)
        let restore = try #require(app.restore.model)
        await restore.load()
        #expect(app.setupReminder?.contains("add each of them again") == true)
        let snapshot = try #require(restore.snapshot)
        #expect(restore.name(of: restore.folder) == "Home folder")
        await restore.restore(restore.toRestore, from: snapshot, into: program.folder)
        guard case .done(.complete, let restored) = restore.work else {
            Issue.record("\(restore.work)")
            return
        }
        #expect(
            FileManager.default.contentsEqual(
                atPath: home.path, andPath: restored.path + home.path))
        app.restore.close()

        // The old ones stay, and the new ones go next to them.
        mac.folder = program.disk
        _ = try await setUp(folderName: "New")
        #expect(app.title == "Backed up" && !app.needsAttention && !app.needsSetup)
        #expect(try await app.one.backend.snapshots().count == 1)
        #expect(try await backend.openExisting(.folder(old), key: key).snapshots().count == 1)
    }
}

extension BackupLock {
    /// Holds the lock as another program would.
    fileprivate static func held(
        in store: JSONStore, _ body: @MainActor () async throws -> Void
    ) async throws {
        let file = store.folder.appending(path: lockFile).path
        let descriptor = open(file, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        defer { close(descriptor) }
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        // A program that is just being started somewhere else has a copy of the descriptor for a moment.
        defer { flock(descriptor, LOCK_UN) }
        try await body()
    }
}
