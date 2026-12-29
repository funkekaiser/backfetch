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
    private func setUp(folderName: String = "Backfetch") async throws -> RecoveryKey {
        let setup = SetupModel(
            backend: backend, mac: mac, onFinish: { await app.setupFinished(jobProblem: $0) })
        setup.pickFolder()
        setup.folderName = folderName
        for _ in 0..<2 { await setup.next() }
        // All of them can be opened, so this goes on to the sheet.
        await setup.askForFolders()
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
        #expect(app.problem == nil)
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
        #expect(app.title == "Needs your attention" && app.hasMissedFiles)
        #expect(mac.notices.map(\.title) == ["Your backup is incomplete"])
        guard case .incomplete(let missed) = app.state.status?.lastAttempt?.outcome else {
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

    @Test func aBackupIsStoppedAndTheNextOneWorks() async throws {
        _ = try await setUp()
        let slow = home.appending(path: "slow").path
        try #require(FileManager.default.createFile(atPath: slow, contents: nil))
        try #require(truncate(slow, 400_000_000_000) == 0)
        await app.backUpNow()
        try await program.wait {
            try backend.store.read(BackupProgress.self, from: FileName.progress)?.counters != nil
        }
        await app.refresh()
        #expect(app.title == "Backing up" && !app.text.contains("Backing up"))
        await app.stop()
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
        await app.restore.load()
        #expect(app.restore.problem == DestinationNotConnected().description)
        #expect(app.restore.snapshots == nil)
        app.restoreWindowClosed()

        try program.attachDisk()
        // As launchd does then. The last backup is only seconds old, and nobody has asked for another one.
        try backend.launchJob.start()
        try await waitForJob()
        #expect(app.title == "Backed up")
        try await backUp()
        #expect(app.title == "Backed up")
        await app.restore.load()
        #expect(app.restore.snapshots?.count == 3 && app.restore.problem == nil)

        let folder = program.disk.appending(path: "Backfetch")
        try FileManager.default.moveItem(at: folder, to: program.disk.appending(path: "old"))
        try await backUp()
        #expect(app.title == "Needs your attention" && app.text.contains("The last backup failed"))
        #expect(app.text.contains("no longer in its place"))
        #expect(mac.notices.map(\.title) == ["Your backup failed"])
        // No new backup was begun in its place.
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        try FileManager.default.moveItem(at: program.disk.appending(path: "old"), to: folder)
        try await backUp()
        #expect(app.title == "Backed up")
    }

    @Test func anUnreadableStatusGoesAwayWithTheNextBackup() async throws {
        _ = try await setUp()
        try Data("damaged".utf8).write(to: backend.store.folder.appending(path: FileName.status))
        await app.refresh()
        #expect(app.needsAttention && !app.needsSetup && app.canBackUp)
        await app.backUpNow()
        try await program.wait { (try? program.status()?.lastAttempt) != nil }
        try await waitForJob()
        #expect(app.title == "Backed up" && app.problem == nil && !app.needsAttention)
    }

    /// As after an update, when macOS no longer lets the app read it.
    @Test func theKeyIsLostAndEnteredAgain() async throws {
        let key = try await setUp()
        try backend.secrets.remove(SecretName.recoveryKey)
        try await backUp()
        #expect(app.needsAttention && app.text.contains("Enter the recovery key again"))
        let settings = SettingsModel(backend: backend, mac: mac)
        await settings.load()
        settings.isEnteringKeys = true
        settings.typedKey = key.text
        let last = try program.status()?.lastAttempt?.start
        await settings.saveKeys(for: app)
        #expect(settings.problem == nil && app.problem == nil)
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
        await app.repairJob()
        #expect(app.jobProblem == LaunchProblem.moved.description && app.needsAttention)
        #expect(mac.notices.count == 1)

        moved.launchJob.program = place.appending(path: "Contents/MacOS/Backfetch")
        var uptime: TimeInterval = 0
        let app = AppModel(backend: moved, mac: mac, uptime: { uptime })
        let plist = backend.launchJob.folder.appending(path: "app.backfetch.job.plist")
        func isRepaired() throws -> Bool {
            try String(contentsOf: plist, encoding: .utf8).contains(place.path)
        }
        // Opened again while a backup runs, which must not be ended.
        try await BackupLock.held(in: backend.store) {
            await app.repairJob()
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
        #expect(app.jobProblem == nil && !app.needsAttention)
    }

    /// The way on if the disk is lost, damaged or too small.
    @Test func thePlaceOfTheBackupsIsChanged() async throws {
        let key = try await setUp()
        let settings = SettingsModel(backend: backend, mac: mac)
        await settings.load()
        await settings.leaveOut(paths: [home.appending(path: "Documents").path])

        let setup = SetupModel(
            backend: backend, mac: mac, isChange: true,
            onFinish: { await app.setupFinished(jobProblem: $0) })
        setup.pickFolder()
        await setup.next()
        // The folder in use.
        #expect(setup.step == .destination)
        #expect(setup.problem?.contains("Restore from an Existing Backup") == true)
        setup.folderName = "New"
        await setup.next()
        #expect(setup.step == .sheet && setup.sheet?.key == key)
        await setup.next()
        let groups = key.text.split(separator: "-").map(String.init)
        for number in setup.groups { setup.typed[number] = groups[number - 1] }
        await setup.next()
        #expect(setup.step == .done && setup.problem == nil)
        try await waitForJob()
        #expect(app.title == "Backed up" && mac.notices.isEmpty)
        #expect(try await backend.snapshots().count == 1)
        let old = program.disk.appending(path: "Backfetch")
        #expect(try await backend.openExisting(.folder(old), key: key).snapshots().count == 1)
        await settings.load()
        #expect(settings.leftOut.count == 1)
    }

    @Test func aSecondPlaceIsAddedAndRemovedAgain() async throws {
        let key = try await setUp()
        try await Task.detached { [program] in try program.createSecondDisk() }.value
        let backend = try program.backend(for: .second)
        let second = AppModel(place: .second, backend: backend, mac: mac)
        let places = Places(first: app, second: second)
        await places.refresh()
        #expect(places.listed.count == 1)

        let setup = SetupModel(
            place: .second, backend: backend, first: self.backend, mac: mac,
            onFinish: { await second.setupFinished(jobProblem: $0) })
        setup.pickFolder()
        setup.folderName = "Other"
        await setup.next()
        // The disk of the first place.
        #expect(setup.step == .destination && setup.problem != nil)
        mac.folder = program.secondDisk
        setup.pickFolder()
        await setup.next()
        #expect(setup.step == .sheet && setup.sheet?.key == key, "\(setup.problem ?? "")")
        #expect(setup.steps == [.destination, .sheet, .check, .done])
        await setup.next()
        let groups = key.text.split(separator: "-").map(String.init)
        for number in setup.groups { setup.typed[number] = groups[number - 1] }
        await setup.next()
        #expect(setup.step == .done && setup.problem == nil, "\(setup.problem ?? "")")
        try await program.waitForJob(.second)
        second.stopWatching()
        await places.refresh()
        #expect(places.listed.map(\.name) == ["Test", "Second"])
        #expect(places.listed.map(\.title) == ["Backed up", "Backed up"])

        // One disk away does not concern the other.
        try program.detachDisk()
        try await backUp()
        await places.refresh()
        #expect(places.listed.map(\.title) == ["Waiting for the backup disk", "Backed up"])
        try program.attachDisk()

        await second.remove()
        #expect(second.problem == nil && places.listed.count == 1 && app.name == nil)
        let plist = self.backend.launchJob.folder.appending(path: "app.backfetch.job.second.plist")
        #expect(!FileManager.default.fileExists(atPath: plist.path))
        try await backUp()
        #expect(app.title == "Backed up" && mac.notices.isEmpty)
        // What was stored there stays, and the sheet still opens it.
        let old = program.secondDisk.appending(path: "Other")
        #expect(try await self.backend.openExisting(.folder(old), key: key).snapshots().count == 1)
    }

    @Test func damagedSettingsAreReplacedAndTheOldBackupsAreRestored() async throws {
        let key = try await setUp()
        try Data("damaged".utf8).write(
            to: backend.store.folder.appending(path: FileName.config))
        await app.repairJob()
        #expect(app.needsSetup && app.needsAttention)
        #expect(app.text == DamagedSettings().description && mac.notices.count == 1)

        let old = program.disk.appending(path: "Backfetch", directoryHint: .isDirectory)
        let setup = SetupModel(backend: backend, mac: mac, onOpen: { app.showInRestore($0) })
        setup.chooseExisting(true)
        setup.pickFolder()
        setup.typedKey = key.text
        await setup.next()
        // This is the disk, and the backup is in a folder on it.
        #expect(setup.problem?.contains("no backup in this place") == true)
        mac.folder = old
        setup.pickFolder()
        setup.typedKey = RecoveryKey.random().text
        await setup.next()
        #expect(setup.problem != nil && !app.canOpenRestore)
        setup.typedKey = key.text
        await setup.next()
        #expect(setup.problem == nil)
        await app.restore.load()
        let snapshot = try #require(app.restore.snapshot)
        #expect(app.restore.name(of: app.restore.folder) == "Home folder")
        await app.restore.restore(app.restore.toRestore, from: snapshot, into: program.folder)
        guard case .done(.complete, let restored) = app.restore.work else {
            Issue.record("\(app.restore.work)")
            return
        }
        #expect(
            FileManager.default.contentsEqual(
                atPath: home.path, andPath: restored.path + home.path))
        app.restoreWindowClosed()

        // The old ones stay, and the new ones go next to them.
        mac.folder = program.disk
        _ = try await setUp(folderName: "New")
        #expect(app.title == "Backed up" && !app.needsAttention && !app.needsSetup)
        #expect(try await backend.snapshots().count == 1)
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
