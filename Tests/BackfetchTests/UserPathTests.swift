import BackfetchCore
import Foundation
import Testing

@testable import Backfetch
@testable import BackfetchEngine

/// What a user meets one after the other, through the windows, with the real program and a disk image as the backup
/// disk.
@MainActor
struct UserPathTests {
    private let program: RealProgram
    private let backend: LiveBackend
    private let mac: TestMac
    private let app: AppModel
    private let disk: DiskImage
    private var home: URL { program.folder.appending(path: "home") }

    init() throws {
        program = try RealProgram(isSetUp: false)
        backend = try program.backend()
        mac = TestMac(home: program.folder.appending(path: "home").path)
        app = AppModel(backend: backend, mac: mac)
        disk = try DiskImage(in: program.folder)
        for name in ["Documents/a.txt", "Library/Mobile Documents/com~apple~CloudDocs/Film.mov"] {
            try program.write(name, to: "../home/\(name)")
        }
        mac.folder = disk.mountPoint
    }

    /// From the first page to the end. Returns the recovery key, as on the printed sheet.
    private func setUp(folderName: String = "Backfetch") async throws -> RecoveryKey {
        let setup = SetupModel(
            backend: backend, mac: mac, onFinish: { await app.setupFinished(jobProblem: $0) })
        setup.pickFolder()
        setup.folderName = folderName
        for _ in 0..<2 { await setup.next() }
        await setup.askForFolders()
        await setup.next()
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
        try program.waitForJob()
        await app.refresh()
    }

    private func backUp() async throws {
        let last = try program.status()?.lastAttempt?.start
        await app.backUpNow()
        #expect(app.problem == nil)
        try program.wait { try program.status()?.lastAttempt?.start != last }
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
        try program.wait {
            try backend.store.read(BackupProgress.self, from: FileName.progress)?.counters != nil
        }
        await app.refresh()
        #expect(app.title == "Backing up" && !app.text.contains("Backing up"))
        await app.stop()
        try await waitForJob()
        #expect(app.canBackUp && app.text.contains("It was stopped before it was finished."))
        try FileManager.default.removeItem(atPath: slow)
        try await backUp()
        #expect(app.title == "Backed up" && !app.needsAttention)
    }

    @Test func theDiskIsMissingAndThenItsFolder() async throws {
        _ = try await setUp()
        try disk.detach()
        try await backUp()
        #expect(app.title == "Waiting for the backup disk" && !app.needsAttention)
        await app.restore.load()
        #expect(app.restore.problem == DestinationNotConnected().description)
        #expect(app.restore.snapshots == nil)
        app.restoreWindowClosed()

        try disk.attach()
        try await backUp()
        #expect(app.title == "Backed up")
        await app.restore.load()
        #expect(app.restore.snapshots?.count == 2 && app.restore.problem == nil)

        let folder = disk.mountPoint.appending(path: "Backfetch")
        try FileManager.default.moveItem(at: folder, to: disk.mountPoint.appending(path: "old"))
        try await backUp()
        #expect(app.title == "Needs your attention" && app.text.contains("The last backup failed"))
        #expect(mac.notices.map(\.title) == ["Your backup failed"])
        // No new backup was begun in its place.
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        try FileManager.default.moveItem(at: disk.mountPoint.appending(path: "old"), to: folder)
        try await backUp()
        #expect(app.title == "Backed up")
    }

    @Test func anUnreadableStatusGoesAwayWithTheNextBackup() async throws {
        _ = try await setUp()
        try Data("damaged".utf8).write(to: backend.store.folder.appending(path: FileName.status))
        await app.refresh()
        #expect(app.needsAttention && !app.needsSetup && app.canBackUp)
        await app.backUpNow()
        try program.wait { (try? program.status()?.lastAttempt) != nil }
        try await waitForJob()
        #expect(app.title == "Backed up" && app.problem == nil && !app.needsAttention)
    }

    @Test func theAppWasMoved() async throws {
        _ = try await setUp()
        var moved = backend
        let place = program.folder.appending(path: "Applications/Backfetch.app")
        moved.launchJob.program = place.appending(path: "Contents/MacOS/Backfetch")
        let app = AppModel(backend: moved, mac: mac)
        await app.repairJob()
        #expect(app.jobProblem == nil && !app.needsAttention)
        for name in ["job", "login"] {
            let plist = backend.launchJob.folder.appending(path: "app.backfetch.\(name).plist")
            #expect(try String(contentsOf: plist, encoding: .utf8).contains(place.path))
        }
        try program.waitForJob()
    }

    @Test func damagedSettingsAreReplacedAndTheOldBackupsAreRestored() async throws {
        let key = try await setUp()
        try Data("damaged".utf8).write(
            to: backend.store.folder.appending(path: FileName.config))
        await app.repairJob()
        #expect(app.needsSetup && app.needsAttention)
        #expect(app.text == DamagedSettings().description && mac.notices.count == 1)

        let old = disk.mountPoint.appending(path: "Backfetch", directoryHint: .isDirectory)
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
        mac.folder = disk.mountPoint
        _ = try await setUp(folderName: "New")
        #expect(app.title == "Backed up" && !app.needsAttention && !app.needsSetup)
        #expect(try await backend.snapshots().count == 1)
        #expect(try await backend.openExisting(.folder(old), key: key).snapshots().count == 1)
    }
}

/// A disk in memory, mounted inside the temporary folder. Setup refuses a disk image that is stored on the disk of
/// the home folder.
final class DiskImage {
    let mountPoint: URL
    private let device: String

    init(in folder: URL) throws {
        mountPoint = folder.appending(path: "disk", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: false)
        // 40 MB, in blocks of 512 bytes.
        let output = try Self.run("/usr/bin/hdiutil", "attach", "-nomount", "ram://80000")
        device = String(try #require(output.firstMatch(of: /\/dev\/disk\d+/)).output)
        try Self.run("/sbin/newfs_hfs", "-v", "Test", device)
        try attach()
    }

    deinit {
        // Together, even with force, macOS often says that the disk is busy.
        try? detach()
        _ = try? Self.run("/usr/bin/hdiutil", "detach", "-force", device)
    }

    func attach() throws {
        try Self.run("/sbin/mount", "-t", "hfs", "-o", "nobrowse", device, mountPoint.path)
    }

    func detach() throws { try Self.run("/sbin/umount", "-f", mountPoint.path) }

    @discardableResult
    private static func run(_ program: String, _ arguments: String...) throws -> String {
        let result = try Tool.run(URL(filePath: program), arguments, timeout: 60)
        guard result.code == 0 else { throw POSIXError(.EIO, userInfo: [program: result.errors]) }
        return result.output
    }
}
