import BackfetchCore
import Foundation
import IOKit.pwr_mgt
import Synchronization
import Testing

@testable import BackfetchEngine

@Suite(.ownThreads)
struct LiveBackendTests {
    private let test: BackupJobTests
    private let backend: LiveBackend
    /// The only one.
    private var destination: any DestinationBackend { backend.destination(test.id) }
    private var label: String { "app.backfetch.job.\(test.id.uuidString)" }

    init() throws {
        test = try BackupJobTests()
        let scratch = test.scratch
        // Notes what it is asked for, and does nothing.
        let launchctl = try scratch.fakeRestic("echo $1 >>'\(scratch.path(of: "calls"))'")
            .executable
        backend = LiveBackend(
            root: test.root, secrets: test.secrets, restic: test.job.restic,
            cacheDirectory: test.job.cacheDirectory,
            launchJobs: LaunchJobs(
                program: try scratch.fakeApp(),
                folder: scratch.url.appending(path: "LaunchAgents"), launchctl: launchctl),
            home: test.source, confirmOwner: {})
    }

    private var isRequested: Bool {
        FileManager.default.fileExists(
            atPath: test.store.folder.appending(path: BackupRequest.file).path)
    }

    // MARK: - The situation

    @Test func theSituationComesFromTheFilesAndTheLock() async throws {
        #expect(try await destination.situation() == .notSetUp)
        try test.setUp()
        #expect(try await destination.situation() == .idle(Status()))
        let status = try test.job.run()
        #expect(try await destination.situation() == .idle(status))
        // Left behind by a crash.
        let progress = BackupProgress(phase: .checking)
        try test.store.write(progress, to: FileName.progress)
        #expect(try await destination.situation() == .idle(status))

        let descriptor = open(
            test.store.folder.appending(path: BackupLock.lockFile).path, O_RDWR | O_CLOEXEC)
        defer { close(descriptor) }
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        #expect(try await destination.situation() == .running(progress, status))
        try Data("damaged".utf8).write(
            to: test.store.folder.appending(path: FileName.progress))
        #expect(try await destination.situation() == .running(nil, status))
    }

    /// A crash or a power cut in the middle of a backup that had its turn after a wait. It no longer waits.
    @Test(arguments: [.waitingForWiFi, .waitingForDisk] as [Status.Outcome])
    func aBackupThatWasCutOffDoesNotWait(wait: Status.Outcome) async throws {
        try test.setUp()
        let time = Date.now - 3600
        var status = Status()
        status.record(.init(start: time - 60, end: time - 50, outcome: .complete(vanished: [])))
        // It became a hotspot during that turn.
        status.beginTurn(at: time)
        status.record(.init(start: time, end: time + 9, outcome: wait))
        try test.store.write(status, to: FileName.status)
        #expect(try await destination.situation() == .idle(status))

        status.beginTurn(at: time + 600)
        try test.store.write(status, to: FileName.status)
        let situation = try await destination.situation()
        #expect(situation.status?.lastAttempt?.outcome == .stopped)
        #expect(situation.words(now: .now).hasPrefix("The last backup was stopped before"))
        #expect(situation.needsAttention(now: .now))
        // The next one waits again.
        status.record(.init(start: .now, end: .now, outcome: wait))
        try test.store.write(status, to: FileName.status)
        #expect(try await destination.situation() == .idle(status))
    }

    @Test func aDamagedFileIsAnErrorAndNotAnEmptyOne() async throws {
        try test.setUp()
        try Data("damaged".utf8).write(to: test.store.folder.appending(path: FileName.status))
        await #expect(throws: UnreadableStatus.self) { try await destination.situation() }
        try Data("damaged".utf8).write(to: test.root.folder.appending(path: FileName.config))
        await #expect(throws: DamagedSettings()) { try await destination.situation() }
        await #expect(throws: DamagedSettings()) { try await destination.backUpNow() }
    }

    /// Migration Assistant copies them. The Mac has no backup of its own then.
    @Test func settingsFromAnotherMacCountAsNotSetUp() async throws {
        try test.setUp()
        var copied = try test.configuration()
        copied.host = "another Mac"
        try test.save(copied)
        #expect(try await destination.situation() == .notSetUp)
        #expect(try await backend.settings() == nil)
        await #expect(throws: NotSetUp.self) { try await destination.backUpNow() }
        await #expect(throws: NotSetUp.self) { try await backend.change(Selection()) }
        await #expect(throws: NotSetUp.self) { try await destination.snapshots() }
        try await backend.repairSharedParts()
        try await destination.repairBackgroundJob()
        #expect(!FileManager.default.fileExists(atPath: backend.launchJobs.folder.path))
    }

    /// Also after a restart, because the settings know when it was added.
    @Test func aFirstBackupThatWaitsForDaysIsKnown() async throws {
        for (days, isOverdue) in [(4.0, false), (8, true)] {
            var settings = BackupSettings(host: try ThisMac.id(), selection: Selection())
            let new = SavedDestination(
                added: .now - days * 86_400,
                destination: .folder(try .init(volume: UUID(), path: "a")),
                repositoryID: "a")
            settings.add(new)
            try test.saved.save(settings)
            let store = try test.saved.createStore(of: new.id)
            try store.write(BackupProgress(phase: .waiting), to: FileName.progress)
            let lock = store.folder.appending(path: BackupLock.lockFile).path
            let descriptor = open(lock, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
            defer { close(descriptor) }
            try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
            // A program that is just being started somewhere else has a copy of the descriptor for a moment.
            defer { flock(descriptor, LOCK_UN) }
            let situation = try await backend.destination(new.id).situation()
            #expect(situation.isWaiting && situation.needsAttention(now: .now) == isOverdue)
        }
    }

    @Test func aChangeOfOneSettingKeepsTheOthers() async throws {
        try test.setUp()
        await #expect(throws: SetupProblem.diskNeedsNoLimit) {
            try await destination.setSizeLimit(5)
        }
        var settings = BackupSettings(host: try ThisMac.id(), selection: Selection())
        settings.add(
            SavedDestination(
                id: test.id,
                destination: .s3(
                    try .init(
                        endpoint: "https://s3.example.com", bucket: "a", prefix: nil, region: "eu")
                ), repositoryID: "a"))
        try test.saved.save(settings)
        try await destination.setSizeLimit(5)
        try await backend.setOpensAtLogin(false)
        try await backend.change(Selection(scope: .everything))
        settings.setSizeLimit(5, of: test.id)
        settings.opensAtLogin = false
        settings.selection = Selection(scope: .everything)
        #expect(try await backend.settings() == settings)
    }

    // MARK: - Setup

    /// The settings are saved by then, so setup cannot be done again.
    @Test func ifTheJobCannotBeInstalledTheNextStartOfTheAppRepairsIt() async throws {
        let fixture = try SetupFixture()
        let scratch = fixture.scratch
        let isBroken = scratch.path(of: "broken")
        // Knows the job once it was installed.
        let launchctl = try scratch.fakeRestic(
            """
            cd '\(scratch.url.path)'; echo $1 >>calls
            case $1 in
              print) [ -f loaded ] || exit 113 ;;
              bootstrap) [ ! -f broken ] || exit 5; touch loaded ;;
            esac
            """
        ).executable
        try scratch.write("", to: "broken")
        let app = try scratch.fakeApp()
        func openApp() -> LiveBackend {
            LiveBackend(
                root: fixture.store, secrets: fixture.secrets, restic: scratch.restic().executable,
                cacheDirectory: scratch.url.appending(path: "cache"),
                launchJobs: LaunchJobs(
                    program: app,
                    folder: scratch.url.appending(path: "LaunchAgents"), launchctl: launchctl),
                home: scratch.path(of: "home"), setup: fixture.setup())
        }
        func destination() async throws -> any DestinationBackend {
            openApp().destination(try fixture.only().id)
        }
        func repair() async throws {
            let shared = await Task { try await openApp().repairSharedParts() }.result
            try await destination().repairBackgroundJob()
            try shared.get()
        }
        let backend = openApp()
        try await backend.prepare(.folder(fixture.disk))
        #expect(!FileManager.default.fileExists(atPath: scratch.path(of: "calls")))
        let off = await #expect(throws: HourlyBackupsOff.self) {
            try await backend.finishSetup(
                keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        }
        #expect(off?.reason == LaunchProblem.notTurnedOn(5).description)
        #expect(try off?.destination == fixture.only().id)
        #expect(try await destination().situation() == .idle(Status()))

        await #expect(throws: LaunchProblem.notTurnedOn(5)) {
            try await repair()
        }
        try FileManager.default.removeItem(atPath: isBroken)
        try await repair()
        #expect(try scratch.calls(of: "bootstrap") == 3)
        // Nothing left to repair.
        try await repair()
        #expect(try scratch.calls(of: "bootstrap") == 3)

        // Opening at login stays off, whatever else is repaired, and the job stays on.
        let login = scratch.path(of: "LaunchAgents/app.backfetch.login.plist")
        #expect(FileManager.default.fileExists(atPath: login))
        try await openApp().setOpensAtLogin(false)
        try await openApp().change(Selection(scope: .everything))
        try FileManager.default.removeItem(atPath: scratch.path(of: "loaded"))
        try await repair()
        #expect(try scratch.calls(of: "bootstrap") == 4)
        #expect(!FileManager.default.fileExists(atPath: login))
        #expect(try await openApp().settings()?.opensAtLogin == false)
        // Turned on, it is put back if it is lost.
        try await openApp().setOpensAtLogin(true)
        try FileManager.default.removeItem(atPath: login)
        try await repair()
        #expect(FileManager.default.fileExists(atPath: login))
        #expect(try scratch.calls(of: "bootstrap") == 4)

        // If that does not work, the backups are repaired all the same.
        try FileManager.default.removeItem(atPath: login)
        try scratch.write("", to: "LaunchAgents/app.backfetch.login.plist/in the way")
        try FileManager.default.removeItem(atPath: scratch.path(of: "loaded"))
        await #expect(throws: LaunchProblem.self) { try await repair() }
        #expect(try scratch.calls(of: "bootstrap") == 5)
    }

    /// Otherwise the user would only hear of it when everything else is done.
    @Test func setupBeginsOnlyWithAnAppThatStaysWhereItIs() async throws {
        let fixture = try SetupFixture()
        var backend = LiveBackend(
            root: fixture.store, secrets: fixture.secrets,
            restic: fixture.scratch.restic().executable,
            cacheDirectory: fixture.scratch.url.appending(path: "cache"),
            launchJobs: backend.launchJobs, home: fixture.scratch.path(of: "home"),
            setup: fixture.setup())
        let app = backend.launchJobs.program
        backend.launchJobs.program = URL(
            filePath: "/private/var/AppTranslocation/1/d/Backfetch.app/Contents/MacOS/Backfetch")
        await #expect(throws: LaunchProblem.notMoved) {
            try await backend.prepare(.folder(fixture.disk))
        }
        #expect(try fixture.secrets.secret(for: SecretName.recoveryKey) == nil)
        #expect(!FileManager.default.fileExists(atPath: fixture.disk.path + "/config"))
        backend.launchJobs.program = app
        try await backend.prepare(.folder(fixture.disk))
        #expect(FileManager.default.fileExists(atPath: fixture.disk.path + "/config"))
    }

    @Test func showingTheSheetAndSetupBeginANewYear() async throws {
        let fixture = try SetupFixture()
        let scratch = fixture.scratch
        let launchctl = try scratch.fakeRestic("exit 5").executable
        let app = try scratch.fakeApp()
        func backend(
            confirmOwner: @escaping @Sendable () async throws -> Void = {}
        ) -> LiveBackend {
            LiveBackend(
                root: fixture.store, secrets: fixture.secrets, restic: scratch.restic().executable,
                cacheDirectory: scratch.url.appending(path: "cache"),
                launchJobs: LaunchJobs(
                    program: app,
                    folder: scratch.url.appending(path: "LaunchAgents"), launchctl: launchctl),
                home: scratch.path(of: "home"), setup: fixture.setup(confirmOwner: confirmOwner))
        }
        func isDue() async throws -> Bool? { try await backend().sheetReminder()?.isDue(now: .now) }

        let first = backend()
        try await first.prepare(.folder(fixture.disk))
        _ = try await first.newRecoverySheet()
        #expect(try await isDue() == nil)
        // Setup is finished, even if the job does not start.
        await #expect(throws: HourlyBackupsOff.self) {
            try await first.finishSetup(
                keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        }
        #expect(try await isDue() == false)

        try await first.save(SheetReminder(seen: nil))
        await #expect(throws: OwnerNotConfirmed.self) {
            try await backend { throw OwnerNotConfirmed(reason: "no") }
                .destination(fixture.only().id).recoverySheet()
        }
        #expect(try await isDue() == true)
        _ = try await backend().destination(fixture.only().id).recoverySheet()
        #expect(try await isDue() == false)
    }

    /// A backup that starts while somebody asks must get the lock.
    @Test func askingForTheLockNeverTakesIt() throws {
        #expect(try !BackupLock.isHeld(in: test.store))
        #expect(
            !FileManager.default.fileExists(
                atPath: test.store.folder.appending(path: BackupLock.lockFile).path))
        let isOver = Mutex(false)
        let store = try test.saved.createStore(of: test.id)
        let asked = DispatchGroup()
        for _ in 0..<4 {
            asked.enter()
            Thread.detachNewThread {
                while !isOver.withLock({ $0 }) { _ = try? BackupLock.isHeld(in: store) }
                asked.leave()
            }
        }
        for _ in 0..<200 {
            let isHeld = try BackupLock.run(in: store) {
                try BackupLock.isHeld(in: store)
            }
            #expect(isHeld)
        }
        isOver.withLock { $0 = true }
        asked.wait()
        #expect(try !BackupLock.isHeld(in: store))
    }

    // MARK: - Settings

    /// The app can be opened again meanwhile, and its hourly repair must not turn the backups on.
    @Test func turnedOffItStaysOffUntilItIsTurnedOn() async throws {
        await #expect(throws: NotSetUp.self) { try await self.backend.turnOff() }
        await #expect(throws: NotSetUp.self) { try await self.backend.turnOn() }
        try test.setUp()
        let status = try test.job.run()
        var backend = backend
        let launchctl = try test.scratch.fakeRestic(
            """
            cd '\(test.scratch.url.path)'; echo $1 >>calls
            [ -f "refuse-$1" ] && exit 5
            case $1 in
              print) [ -f loaded ] || exit 113 ;;
              bootout) [ -f loaded ] || exit 3; rm loaded ;;
              bootstrap) touch loaded ;;
            esac
            """
        ).executable
        backend.launchJobs.launchctl = launchctl
        let changed = backend
        var destination: any DestinationBackend { changed.destination(test.id) }
        func repair() async throws {
            try await changed.repairSharedParts()
            try await destination.repairBackgroundJob()
        }
        let folder = backend.launchJobs.folder
        func files() throws -> [String] {
            try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        }
        let both = ["\(label).plist", "app.backfetch.login.plist"]
        try await repair()
        #expect(try files() == both)
        let before = try #require(try await backend.settings())

        try await backend.turnOff()
        #expect(try files().isEmpty)
        #expect(try await destination.situation() == .turnedOff(status))
        // As after a restart of the app.
        try await repair()
        #expect(try files().isEmpty)
        #expect(try test.scratch.calls(of: "bootstrap") == 1)
        await #expect(throws: TurnedOff.self) { try await destination.backUpNow() }
        #expect(!isRequested)
        // Even if launchd still starts the job.
        #expect(throws: TurnedOff.self) { try test.job.run() }
        #expect(try await destination.snapshots().count == 1)
        // Other changes do not turn it on.
        try await backend.setOpensAtLogin(true)
        try await backend.change(Selection())
        #expect(try await destination.situation() == .turnedOff(status))
        #expect(try files().isEmpty)
        try test.saved.save(before)
        try await backend.turnOff()
        // Or nothing would offer to turn it on again.
        let intact = try Data(contentsOf: test.store.folder.appending(path: FileName.status))
        try Data("{".utf8).write(to: test.store.folder.appending(path: FileName.status))
        #expect(try await destination.situation() == .turnedOff(nil))
        try intact.write(to: test.store.folder.appending(path: FileName.status))

        try await backend.turnOn()
        #expect(try files() == both && isRequested)
        #expect(try await backend.settings() == before)
        #expect(try await destination.situation() == .idle(status))
        #expect(try test.scratch.calls(of: "bootstrap") == 2)

        // Launchd refuses. The choice counts all the same, and the next repair does the rest.
        try test.scratch.write("", to: "refuse-bootout")
        await #expect(throws: LaunchProblem.notTurnedOff(5)) { try await backend.turnOff() }
        #expect(try await destination.situation() == .turnedOff(status))
        await #expect(throws: LaunchProblem.notTurnedOff(5)) {
            try await repair()
        }
        try FileManager.default.removeItem(atPath: test.scratch.path(of: "refuse-bootout"))
        try await repair()
        #expect(!FileManager.default.fileExists(atPath: test.scratch.path(of: "loaded")))
    }

    @Test func changesAtTheSameTimeDoNotUndoEachOther() async throws {
        try test.setUp()
        for round in 0..<30 {
            let isOn = round % 2 == 0
            let selection = Selection(scope: isOn ? .everything : .myFiles)
            async let first: Void = backend.change(selection)
            async let second: Void = backend.setOpensAtLogin(isOn)
            _ = try await (first, second)
            let settings = try #require(try await backend.settings())
            #expect(settings.selection == selection && settings.opensAtLogin == isOn)
        }
    }

    @Test func aNewSelectionKeepsAllOtherSettings() async throws {
        await #expect(throws: NotSetUp.self) { try await backend.change(Selection()) }
        #expect(try await backend.settings() == nil)
        try test.setUp()
        let old = try test.configuration()
        var selection = Selection(scope: .everything)
        try selection.leaveOut("/home/Movies", home: "/home")
        try await backend.change(selection)
        let new = try test.configuration()
        #expect(new.selection == selection && new.sources.isEmpty && new.exclusions.isEmpty)
        #expect(new.destination == old.destination && new.repositoryID == old.repositoryID)
    }

    // MARK: - Starting

    @Test func backUpNowLeavesARequestAndStartsTheJob() async throws {
        await #expect(throws: NotSetUp.self) { try await destination.backUpNow() }
        #expect(!isRequested)
        try test.setUp()
        try backend.launchJobs.jobPlist(test.id)
            .write(to: folder().appending(path: "\(label).plist"))
        try await destination.backUpNow()
        #expect(isRequested)
        #expect(try test.scratch.calls(of: "kickstart") == 1)
        #expect(try BackupRequest.take(from: test.store))
        #expect(try !BackupRequest.take(from: test.store))

        try await BackupLock.running(in: test.store) { try await destination.backUpNow() }
        #expect(!isRequested)
        #expect(try test.scratch.calls(of: "kickstart") == 1)
    }

    private func folder() throws -> URL {
        let folder = backend.launchJobs.folder
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// A later start would otherwise back up although it is not time.
    @Test func aRequestDoesNotStayIfTheJobCannotBeStarted() async throws {
        try test.setUp()
        var backend = backend
        backend.launchJobs.launchctl = try test.scratch.fakeRestic("exit 113").executable
        await #expect(throws: LaunchProblem.notTurnedOn(113)) {
            try await backend.live(test.id).backUpNow()
        }
        #expect(!isRequested)
    }

    // MARK: - Restoring

    @Test func showsWhatIsInABackup() async throws {
        try test.setUp()
        for name in ["10", "9", "ü [a]*?/deep/file", "\\/x"] {
            try test.scratch.write("text", to: "source/b/\(name)")
        }
        _ = try test.job.run()
        let id = try #require(try await destination.snapshots().first).id
        let folder = "\(test.source)/b"
        let items = try await destination.files(in: id, folder: folder)
        #expect(items.map(\.path) == ["\\", "9", "10", "ü [a]*?"].map { "\(folder)/\($0)" })
        #expect(items.map(\.kind) == [.folder, .file, .file, .folder])
        #expect(items.map(\.size) == [nil, 4, 4, nil])
        #expect(
            try await destination.files(in: id, folder: items[3].path + "/").map(\.path)
                == ["\(folder)/ü [a]*?/deep"])
        #expect(try await destination.files(in: id, folder: "/").count == 1)
        await #expect(throws: RestoreError.notInSnapshot(["/nowhere"])) {
            try await destination.files(in: id, folder: "/nowhere")
        }
    }

    @Test func restoresAndSaysHowFarItHasGot() async throws {
        try test.setUp()
        try test.scratch.writeRandomFile("source/large", megabytes: 100)
        _ = try test.job.run()
        var backend = backend
        // Slow enough to be seen.
        backend.restic = try test.scratch.wrappedRestic(#"set -- --limit-download 30000 "$@""#)
        let id = try #require(try await backend.live(test.id).snapshots().first).id
        let seen = Mutex<[RestoreProgress]>([])
        let target = test.scratch.url.appending(path: "restored")
        #expect(
            try await backend.live(test.id).restore([test.source], from: id, into: target) {
                progress in
                seen.withLock { $0.append(progress) }
            } == .complete)
        #expect(
            FileManager.default.contentsEqual(
                atPath: test.source, andPath: target.path + test.source))
        let progress = seen.withLock { $0 }
        #expect(!progress.isEmpty && progress.count < 60)
        #expect(progress.allSatisfy { $0.bytesDone <= $0.totalBytes && $0.totalFiles > 0 })
    }

    /// Whether macOS has a wish of this process to stay awake for a restore.
    private static var isKeptAwakeForRestore: Bool {
        var assertions: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&assertions) == kIOReturnSuccess,
            let all = assertions?.takeRetainedValue() as? [NSNumber: [[String: Any]]]
        else { return false }
        return all[NSNumber(value: getpid())]?.contains {
            $0[kIOPMAssertionNameKey] as? String == "Backfetch is restoring files"
        } == true
    }

    /// It can take hours, with nobody at the Mac.
    @Test func theMacIsKeptAwakeDuringARestore() async throws {
        try test.setUp()
        try test.scratch.writeRandomFile("source/large", megabytes: 60)
        _ = try test.job.run()
        var backend = backend
        backend.restic = try test.scratch.wrappedRestic(#"set -- --limit-download 10000 "$@""#)
        let id = try #require(try await backend.live(test.id).snapshots().first).id
        let seen = Mutex<[Bool]>([])
        _ = try await backend.live(test.id).restore(
            [test.source], from: id, into: test.scratch.url.appending(path: "restored")
        ) { _ in
            let isAwake = Self.isKeptAwakeForRestore
            seen.withLock { $0.append(isAwake) }
        }
        #expect(seen.withLock { !$0.isEmpty && $0.allSatisfy(\.self) })
    }

    @Test func cancellingEndsACall() async throws {
        try test.setUp()
        var backend = backend
        let marker = test.scratch.path(of: "waiting")
        backend.restic = try test.scratch.wrappedRestic(
            """
            if [ $command = snapshots ]; then
              trap 'exit 130' INT
              touch '\(marker)'
              while :; do sleep 0.1; done
            fi
            """)
        let call = Task { [backend] in try await backend.live(test.id).snapshots() }
        while !FileManager.default.fileExists(atPath: marker) { usleep(20_000) }
        let start = ContinuousClock.now
        call.cancel()
        await #expect(throws: CancellationError.self) { try await call.value }
        // Without a cancellation, it would wait for 5 minutes. Other tests can hold up this one for a while.
        #expect(start.duration(to: .now) < .seconds(240))
    }

    @Test func aDiskThatIsNotConnectedIsSaid() async throws {
        try test.setUp()
        var changed = try test.configuration()
        changed.destination = .folder(try .init(volume: UUID(), path: "repo"))
        try test.save(changed)
        await #expect(throws: DestinationNotConnected()) { try await destination.snapshots() }
    }
}

extension BackupLock {
    /// Holds the lock as another program would.
    static func running(in store: JSONStore, _ body: () async throws -> Void) async throws {
        let descriptor = open(
            store.folder.appending(path: lockFile).path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        defer { close(descriptor) }
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        // As in `run`: another test that is just starting a process has a copy of the descriptor.
        defer { flock(descriptor, LOCK_UN) }
        try await body()
    }
}
