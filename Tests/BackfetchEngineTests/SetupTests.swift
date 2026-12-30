import BackfetchCore
import BackfetchTestSupport
import Foundation
import Security
import Synchronization
import Testing

@testable import BackfetchEngine

/// Setup in temporary folders, with stand-ins for the keychain and Touch ID.
final class SetupFixture: Sendable {
    let scratch: Scratch
    let secrets = LockableSecretStore()
    let store: JSONStore
    let disk: URL
    let launchd: FakeLaunchd

    init() throws {
        scratch = try Scratch()
        launchd = try FakeLaunchd(in: scratch)
        store = try JSONStore(folder: scratch.url.appending(path: "app"))
        disk = scratch.url.appending(path: "disk")
        for folder in ["disk", "home/Library"] {
            try FileManager.default.createDirectory(
                at: scratch.url.appending(path: folder), withIntermediateDirectories: true)
        }
    }

    /// Like starting the app again: nothing in memory is left.
    ///
    /// - Parameter allowsAnyDisk: because the folder `disk` is on the disk of the home folder.
    func setup(
        restic: URL? = nil, questions: FolderQuestions? = nil,
        limit: TimeInterval = 120,
        allowsAnyDisk: Bool = true,
        confirmOwner: @escaping @Sendable () async throws -> Void = {}
    ) -> Setup {
        Setup(
            root: store, secrets: secrets,
            restic: restic ?? scratch.restic().executable,
            cacheDirectory: scratch.url.appending(path: "cache"),
            home: scratch.path(of: "home"), questions: questions, limit: limit,
            refuseDiskInUse: allowsAnyDisk ? { @Sendable _ in } : nil, confirmOwner: confirmOwner)
    }

    /// The app with this setup, also as after a new start.
    func backend(setup: Setup? = nil) -> LiveBackend {
        LiveBackend(
            root: store, secrets: secrets, restic: scratch.restic().executable,
            cacheDirectory: scratch.url.appending(path: "cache"), launchJobs: launchd.jobs,
            home: scratch.path(of: "home"), setup: setup ?? self.setup())
    }

    var savedKey: RecoveryKey {
        get throws {
            try RecoveryKey(typed: #require(try secrets.secret(for: SecretName.recoveryKey)))
        }
    }

    /// What a user with the right sheet types.
    func groups(_ numbers: [Int] = RecoveryKey.randomGroups()) throws -> [Int: String] {
        let all = try savedKey.text.split(separator: "-").map(String.init)
        return Dictionary(uniqueKeysWithValues: numbers.map { ($0, all[$0 - 1]) })
    }

    /// Does all steps at once.
    @discardableResult
    func finish(on folder: URL? = nil, selection: Selection = Selection()) async throws -> UUID {
        let setup = setup()
        try await setup.prepare(.folder(folder ?? disk))
        return try await setup.finishSetup(
            keyGroups: groups(), selection: selection, sizeLimit: nil)
    }

    var saved: SavedSettings { SavedSettings(root: store) }

    func settings() throws -> BackupSettings? { try saved.saved() }

    /// The settings of the only destination.
    func only() throws -> SavedDestination {
        let destinations = try #require(try settings()).destinations
        try #require(destinations.count == 1)
        return destinations[0]
    }

    /// Whether backups could open all repositories with what is saved.
    func canOpen() throws -> Bool {
        let settings = try #require(try settings())
        return try !settings.destinations.isEmpty
            && settings.destinations.allSatisfy {
                try saved.connection(
                    to: $0.id, secrets: secrets, restic: scratch.restic().executable,
                    cacheDirectory: scratch.url.appending(path: "cache")
                ).repository(for: settings.configuration(for: $0)) != nil
            }
    }

    /// All files in the backup folder with their contents.
    func diskContents() throws -> [String: Data?] {
        let paths = try FileManager.default.subpathsOfDirectory(atPath: disk.path)
        return Dictionary(
            uniqueKeysWithValues: paths.map {
                ($0, FileManager.default.contents(atPath: disk.path + "/" + $0))
            })
    }
}

/// Like the keychain after an update: entries from before can be removed, but no longer read.
final class LockableSecretStore: SecretStore {
    private let inner = InMemorySecretStore()
    private let locked = Mutex<Set<String>>([])

    func lock(_ accounts: String...) { locked.withLock { $0.formUnion(accounts) } }

    func secret(for account: String) throws -> String? {
        if locked.withLock({ $0.contains(account) }) {
            throw KeychainFailure(status: errSecAuthFailed)
        }
        return try inner.secret(for: account)
    }

    func add(_ secret: String, for account: String) throws {
        try inner.add(secret, for: account)
    }

    func remove(_ account: String) throws {
        try inner.remove(account)
        locked.withLock { _ = $0.remove(account) }
    }
}

@Suite(.ownThreads)
struct SetupTests {
    private let fixture: SetupFixture
    private var scratch: Scratch { fixture.scratch }

    init() throws { fixture = try SetupFixture() }

    @Test func savesTheSettingsOnlyAtTheEnd() async throws {
        let setup = fixture.setup()
        try await setup.prepare(.folder(fixture.disk))
        #expect(try fixture.settings() == nil)
        let sheet = try await setup.newRecoverySheet()
        #expect(try sheet.key == fixture.savedKey)
        #expect(sheet.place.map(\.value).allSatisfy { $0.hasSuffix("/disk") })
        #expect(try fixture.settings() == nil)

        let selection = Selection(scope: .everything)
        _ = try await setup.finishSetup(
            keyGroups: fixture.groups(), selection: selection, sizeLimit: nil)

        let settings = try #require(try fixture.settings())
        #expect(settings.selection == selection)
        #expect(settings.host == (try ThisMac.id()))
        #expect(settings.destinations.count == 1 && settings.isTurnedOff == nil)
        #expect(try fixture.canOpen())
    }

    /// Setup with damaged settings makes another key if the saved one is lost.
    ///
    /// Every backup to the new destination would fail, and the printed sheet would be wrong.
    @Test func doesNotFinishWithAKeyThatDoesNotOpenTheNewDestination() async throws {
        let setup = fixture.setup()
        try await setup.prepare(.folder(fixture.disk))
        let other = RecoveryKey.random()
        try fixture.secrets.remove(SecretName.recoveryKey)
        try fixture.secrets.add(other.text, for: SecretName.recoveryKey)
        await #expect(throws: RepositoryError.self) {
            try await setup.finishSetup(
                keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        }
        #expect(try fixture.settings() == nil)
        // The key of that sheet is not the one that this setup has made, so it is only for the owner.
        let refused = fixture.setup { throw OwnerNotConfirmed(reason: "no") }
        try await refused.prepare(.folder(scratch.url.appending(path: "new")))
        await #expect(throws: OwnerNotConfirmed.self) { try await refused.newRecoverySheet() }
    }

    /// Whoever prints that sheet and throws the old one away could never open the old backups again.
    @Test func theSheetOfADestinationNeverHasAKeyThatDoesNotFit() async throws {
        try await finish()
        let destination = try fixture.only()
        let old = try fixture.savedKey
        try fixture.secrets.remove(SecretName.recoveryKey)
        try fixture.secrets.add(RecoveryKey.random().text, for: SecretName.recoveryKey)
        let setup = fixture.setup()
        await #expect(throws: SetupProblem.savedKeyDoesNotFit) {
            try await setup.recoverySheet(for: destination)
        }
        try await setup.enterKeysAgain(old, s3Keys: nil, for: destination.id)
        #expect(try await setup.recoverySheet(for: destination).key == old)
    }

    /// The new destination would get a key that does not open it.
    @Test func aKeyThatIsEnteredWhileSetupEndsIsNoticed() async throws {
        try await finish()
        let destination = try fixture.only()
        let key = try fixture.savedKey
        let (wait, began) = (scratch.path(of: "wait"), scratch.path(of: "began"))
        let slow = try scratch.wrappedRestic(
            "while [ -e '\(wait)' ]; do touch '\(began)'; sleep 0.05; done")
        let setup = fixture.setup(restic: slow)
        try await setup.prepare(.folder(scratch.url.appending(path: "new")))
        let groups = try fixture.groups()
        try scratch.write("", to: "wait")
        let late = Task {
            try await setup.finishSetup(keyGroups: groups, selection: Selection(), sizeLimit: nil)
        }
        try await waitUntil { FileManager.default.fileExists(atPath: began) }
        // As if a wrong one had been there until now, and was typed in again.
        try fixture.secrets.remove(SecretName.recoveryKey)
        try fixture.secrets.add(RecoveryKey.random().text, for: SecretName.recoveryKey)
        try FileManager.default.removeItem(atPath: wait)
        await #expect(throws: SetupProblem.changedMeanwhile) { try await late.value }
        #expect(try fixture.only() == destination)
        try await fixture.setup().enterKeysAgain(key, s3Keys: nil, for: destination.id)
        #expect(try fixture.canOpen())
    }

    @Test func anotherChangeOfTheSettingsDoesNotUndoTheNewDestination() async throws {
        try await finish()
        let setup = fixture.setup()
        try await setup.prepare(.folder(scratch.url.appending(path: "new")))
        let groups = try fixture.groups()
        let (began, isFinished) = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
        let saved = fixture.saved
        async let change: Void = onOwnThread { _ in
            try saved.change {
                began.signal()
                // It has to wait for this, so this ends only with the time limit.
                #expect(isFinished.wait(timeout: .now() + 3) == .timedOut)
                $0.opensAtLogin = false
            }
        }
        try #require(await waits(for: began))
        _ = try await setup.finishSetup(keyGroups: groups, selection: Selection(), sizeLimit: nil)
        isFinished.signal()
        try await change
        let settings = try #require(try fixture.settings())
        #expect(settings.destinations.count == 2 && settings.opensAtLogin == false)
        #expect(try fixture.canOpen())
    }

    @Test func addsUpTheFilesThatWouldBeBackedUp() async throws {
        let questions = FolderQuestions(home: scratch.path(of: "home"), system: .standIn)
        let setup = fixture.setup(questions: questions)
        #expect(try await setup.filesSize(Selection()).bytes == 0)
        try scratch.write("12345", to: "home/Documents/a")
        try scratch.write("not counted", to: "home/Library/Caches/a")
        try scratch.write("123", to: "home/Library/Mail/a")
        // "content", only in iCloud and therefore without space on the disk.
        try scratch.createICloudOnlyFile("home/Library/Mobile Documents/a")
        // Called large, but nearly empty.
        let sparse = scratch.path(of: "home/disk.img")
        try #require(FileManager.default.createFile(atPath: sparse, contents: nil))
        try #require(truncate(sparse, 400_000_000_000) == 0)
        #expect(try await setup.filesSize(Selection()).bytes == 12)
        #expect(try await setup.filesSize(Selection(scope: .everything)).bytes == 15)
        var selection = Selection()
        try selection.leaveOut(scratch.path(of: "home/Documents"), home: scratch.path(of: "home"))
        #expect(try await setup.filesSize(selection).bytes == 7)
    }

    @Test func namesTheFoldersThatCanBeLeftOutWithTheirSizes() async throws {
        let home = scratch.path(of: "home")
        let iCloud = "Library/Mobile Documents/com~apple~CloudDocs"
        for (path, text) in [
            "in no folder": "1", "Documents/a": "12", "Documents/b/c/d": "345",
            "Library/Mail/a": "1234567", "Library/Caches/a": "left out",
            "\(iCloud)/directly in it": "123456", "\(iCloud)/Films/a": "1234",
        ] { try scratch.write(text, to: "home/\(path)") }
        // "content"
        try scratch.createICloudOnlyFile("home/\(iCloud)/Films/b/c")
        try scratch.createICloudOnlyFile("home/Library/Mobile Documents/iCloud~app/a")
        try FileManager.default.createSymbolicLink(
            atPath: "\(home)/link", withDestinationPath: "\(home)/Documents")
        let setup = fixture.setup(questions: FolderQuestions(home: home, system: .standIn))
        func folders(_ size: FilesSize) -> [String] {
            size.folders.map { "\($0.path.dropFirst(home.count + 1)) \($0.bytes)" }
        }
        let size = try await setup.filesSize(Selection())
        #expect(size.bytes == 30 && size.unmeasured.isEmpty)
        let mine = ["\(iCloud)/Films 11", "Library/Mobile Documents/iCloud~app 7", "Documents 5"]
        #expect(folders(size) == mine)
        let all = try await setup.filesSize(Selection(scope: .everything))
        #expect(all.bytes == 37 && Set(folders(all)) == Set(mine + ["Library/Mail 7"]))

        // Left out one after the other, it is the same as measured again.
        var selection = Selection()
        for folder in size.folders {
            try selection.leaveOut(folder.path, home: home)
            #expect(try await setup.filesSize(selection) == size.applying(selection))
        }
    }

    /// Otherwise setup could say that everything fits.
    @Test func whatCannotBeMeasuredIsNamed() async throws {
        let home = scratch.path(of: "home")
        try scratch.write("a", to: "home/locked/a")
        try scratch.createICloudOnlyFile("home/Documents/list in iCloud/a")
        try scratch.setICloudOnly("home/Documents/list in iCloud", true)
        try #require(chmod("\(home)/locked", 0) == 0)
        defer { chmod("\(home)/locked", 0o700) }
        let size = try await fixture.setup(
            questions: FolderQuestions(home: home, system: .standIn)
        ).filesSize(Selection())
        #expect(size.bytes == 0)
        #expect(Set(size.unmeasured) == ["\(home)/locked", "\(home)/Documents/list in iCloud"])
    }

    @Test func measuringCanBeStopped() async throws {
        let (isOpening, release) = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
        defer { release.signal() }
        let hanging = scratch.path(of: "home/Documents")
        try scratch.write("a", to: "home/Documents/a")
        var system = FileSystem.real
        system.openFolder = { path in
            if String(cString: path) == hanging {
                isOpening.signal()
                release.wait()
            }
            return FileSystem.real.openFolder(path)
        }
        let setup = fixture.setup(
            questions: FolderQuestions(
                home: scratch.path(of: "home"), system: system, limit: 3600))
        let task = Task { try await setup.filesSize(Selection()) }
        Thread.detachNewThread {
            isOpening.wait()
            task.cancel()
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func knowsHowMuchFitsOnTheDisk() async throws {
        let setup = fixture.setup()
        await #expect(throws: SetupProblem.noDestination) { try await setup.roomOnDisk() }
        let mountPoint = scratch.url.appending(path: "USB")
        let disk = try MemoryDisk(at: mountPoint)
        try await setup.prepare(.folder(mountPoint.appending(path: "Backfetch")))
        let before = try #require(try await setup.roomOnDisk())
        let free = try #require(Volumes.space(at: mountPoint.path)).free
        // 2% of 40 MB stay free.
        #expect(before < free && before > 30_000_000)
        try scratch.writeRandomFile("USB/other", megabytes: 10)
        let after = try #require(try await setup.roomOnDisk())
        #expect((9_000_000...11_000_000).contains(before - after))
        try disk.unmount()
        await #expect(throws: DestinationNotConnected.self) { try await setup.roomOnDisk() }
    }

    /// Leaving something out counts for all, but only once the new destination is there.
    @Test func whatIsLeftOutWithAFurtherDestinationIsAddedForAll() async throws {
        let home = scratch.path(of: "home")
        var first = Selection(scope: .everything)
        try first.leaveOut("\(home)/Downloads", home: home)
        try await fixture.finish(selection: first)
        let setup = fixture.setup()
        try await setup.prepare(.folder(scratch.url.appending(path: "new")))
        var more = Selection()
        for name in ["Downloads", "Movies"] { try more.leaveOut("\(home)/\(name)", home: home) }
        await #expect(throws: RecoveryKey.WrongGroups.self) {
            try await setup.finishSetup(keyGroups: [:], selection: more, sizeLimit: nil)
        }
        #expect(try fixture.settings()?.selection == first)
        _ = try await setup.finishSetup(
            keyGroups: fixture.groups(), selection: more, sizeLimit: nil)
        try first.leaveOut("\(home)/Movies", home: home)
        #expect(try fixture.settings()?.selection == first)
        #expect(try fixture.settings()?.destinations.count == 2)
    }

    /// Such settings have no list for it. Setup must not say that something is left out if it is not.
    @Test func settingsWithFixedSourcesRefuseToLeaveOutMore() async throws {
        let home = scratch.path(of: "home")
        try await fixture.finish()
        var settings = BackupSettings(
            host: try #require(try fixture.settings()).host, sources: ["\(home)/Documents"],
            exclusions: [])
        settings.add(try fixture.only())
        try fixture.saved.save(settings)
        let setup = fixture.setup()
        try await setup.prepare(.folder(scratch.url.appending(path: "new")))
        var more = Selection()
        try more.leaveOut("\(home)/Documents/Films", home: home)
        await #expect(throws: SetupProblem.cannotLeaveOutMore) {
            try await setup.finishSetup(
                keyGroups: fixture.groups(), selection: more, sizeLimit: nil)
        }
        #expect(try fixture.settings() == settings)
        _ = try await setup.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        #expect(try fixture.settings()?.destinations.count == 2)
    }

    @Test func wrongGroupsSaveNothing() async throws {
        let setup = fixture.setup()
        try await setup.prepare(.folder(fixture.disk))
        // No key contains a zero.
        let wrong = try fixture.groups([2, 5, 7]).merging([5: "0000"]) { $1 }
        let error = await #expect(throws: RecoveryKey.WrongGroups.self) {
            try await setup.finishSetup(keyGroups: wrong, selection: Selection(), sizeLimit: nil)
        }
        #expect(error?.numbers == [5])
        await #expect(throws: RecoveryKey.WrongGroups.self) {
            try await setup.finishSetup(keyGroups: [:], selection: Selection(), sizeLimit: nil)
        }
        #expect(try fixture.settings() == nil)
        // The sheet can be printed again, and then it works.
        _ = try await setup.newRecoverySheet()
        _ = try await setup.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        #expect(try fixture.settings() != nil)
    }

    private func waits(for semaphore: DispatchSemaphore) async throws -> Bool {
        try await onOwnThread { _ in semaphore.wait(timeout: .now() + 10) == .success }
    }

    @Test func nothingWorksBeforeADestinationIsChosen() async throws {
        let setup = fixture.setup()
        await #expect(throws: SetupProblem.noDestination) {
            try await setup.newRecoverySheet()
        }
        await #expect(throws: SetupProblem.noDestination) {
            try await setup.finishSetup(keyGroups: [:], selection: Selection(), sizeLimit: nil)
        }
        await #expect(throws: NotSetUp.self) {
            try await setup.enterKeysAgain(.random(), s3Keys: nil, for: UUID())
        }
        // After a destination that failed, not even the one before it counts.
        try await setup.prepare(.folder(fixture.disk))
        await #expect(throws: SetupProblem.self) {
            try await setup.prepare(.folder(self.scratch.url.appending(path: "gone/Backfetch")))
        }
        await #expect(throws: SetupProblem.noDestination) {
            try await setup.newRecoverySheet()
        }
    }

    // MARK: Broken off

    enum Break: CaseIterable {
        case beforeTheRepository, afterTheRepository, beforeTheSheet, afterTheSheet,
            afterWrongGroups
    }

    @Test(arguments: Break.allCases)
    func beginsAgainWithTheSameKeyAndRepository(after step: Break) async throws {
        let restic = scratch.restic().executable.path
        let script: String? =
            switch step {
            case .beforeTheRepository: "exit 1"
            case .afterTheRepository: "'\(restic)' \"$@\"; exit 1"
            default: nil
            }
        let wrapped = try script.map {
            try scratch.wrappedRestic("case \" $* \" in *' init '*) \($0) ;; esac")
        }
        let first = fixture.setup(restic: wrapped)
        if script != nil {
            await #expect(throws: RepositoryError.self) {
                try await first.prepare(.folder(self.fixture.disk))
            }
        } else {
            try await first.prepare(.folder(fixture.disk))
        }
        if step == .afterTheSheet { _ = try await first.newRecoverySheet() }
        if step == .afterWrongGroups {
            await #expect(throws: RecoveryKey.WrongGroups.self) {
                try await first.finishSetup(
                    keyGroups: [1: "a"], selection: Selection(), sizeLimit: nil)
            }
        }
        #expect(try fixture.settings() == nil)
        let key = try fixture.savedKey
        let before = try fixture.diskContents()
        #expect(before.isEmpty == (step == .beforeTheRepository))

        let second = fixture.setup()
        try await second.prepare(.folder(fixture.disk))
        #expect(try fixture.savedKey == key)
        if step != .beforeTheRepository { #expect(try fixture.diskContents() == before) }
        #expect(try await second.newRecoverySheet().key == key)
        _ = try await second.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        #expect(try fixture.canOpen())
    }

    @Test func leavesHalfARepositoryAlone() async throws {
        try await fixture.setup().prepare(.folder(fixture.disk))
        // restic writes this file last.
        try FileManager.default.removeItem(at: fixture.disk.appending(path: "config"))
        let before = try fixture.diskContents()
        await #expect(throws: SetupProblem.unfinishedRepository) {
            try await self.fixture.setup().prepare(.folder(self.fixture.disk))
        }
        #expect(try fixture.diskContents() == before)
    }

    @Test func aKeyThatCannotBeReadIsNeverReplaced() async throws {
        try await fixture.setup().prepare(.folder(fixture.disk))
        fixture.secrets.lock(SecretName.recoveryKey)
        let error = await #expect(throws: SetupProblem.self) {
            try await self.fixture.setup().prepare(.folder(self.fixture.disk))
        }
        #expect(error?.description.contains("Keychain Access") == true)
        #expect(error?.description.contains("“recovery-key”") == true)
        #expect(throws: KeychainFailure.self) { try self.fixture.savedKey }
    }

    // MARK: Places that cannot be used

    @Test func refusesTheRepositoryOfSomebodyElse() async throws {
        try scratch.createQuickRepository()
        let foreign = scratch.url.appending(path: "repo")
        let files = { try FileManager.default.subpathsOfDirectory(atPath: foreign.path).sorted() }
        let before = try files()
        await #expect(throws: RepositoryError.alreadyExists) {
            try await self.fixture.setup().prepare(.folder(foreign))
        }
        #expect(try files() == before)
    }

    @Test func refusesABackupWithTheSameKey() async throws {
        try await fixture.setup().prepare(.folder(fixture.disk))
        // As if the settings had been lost after some backups.
        var restic = scratch.restic(password: try fixture.savedKey.text)
        restic.repository = fixture.disk.path
        try scratch.write("x", to: "source/file")
        #expect(
            try restic.run(["backup", scratch.path(of: "source")], onLine: { _ in }).code == 0)
        let before = try fixture.diskContents()
        await #expect(throws: RepositoryError.alreadyExists) {
            try await self.fixture.setup().prepare(.folder(self.fixture.disk))
        }
        #expect(try fixture.diskContents() == before)
    }

    /// Migration Assistant copies settings, keys and status.
    @Test func settingsFromAnotherMacAllowANewSetupButNotItsRepository() async throws {
        let first = fixture.setup()
        try await first.prepare(.folder(fixture.disk))
        _ = try await first.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        var copied = try #require(try fixture.settings())
        copied.host = "another Mac"
        try fixture.store.write(copied, to: FileName.config)

        let setup = fixture.setup()
        await #expect(throws: RepositoryError.alreadyExists) {
            try await setup.prepare(.folder(self.fixture.disk))
        }
        let other = scratch.url.appending(path: "other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try await setup.prepare(.folder(other))
        _ = try await setup.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        let settings = try #require(try fixture.settings())
        #expect(settings.host == (try ThisMac.id()))
        #expect(settings.destinations.count == 1)
        #expect(settings.destinations[0].repositoryID != copied.destinations[0].repositoryID)
    }

    @Test func afterDamagedSettingsSetupCanBeDoneAgain() async throws {
        try await finish()
        var restic = scratch.restic(password: try fixture.savedKey.text)
        restic.repository = fixture.disk.path
        try scratch.write("x", to: "source/file")
        #expect(
            try restic.run(["backup", scratch.path(of: "source")], onLine: { _ in }).code == 0)
        let key = try fixture.savedKey
        let before = try fixture.diskContents()
        let damaged = Data("damaged".utf8)
        try damaged.write(to: fixture.store.folder.appending(path: FileName.config))

        #expect(throws: DamagedSettings()) { try self.fixture.saved.current() }
        await #expect(throws: RepositoryError.alreadyExists) {
            try await self.fixture.setup().prepare(.folder(self.fixture.disk))
        }
        let other = scratch.url.appending(path: "other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        // Broken off once.
        try await fixture.setup().prepare(.folder(other))
        #expect(throws: DamagedSettings()) { try self.fixture.saved.current() }
        let setup = fixture.setup()
        try await setup.prepare(.folder(other))
        #expect(try await setup.newRecoverySheet().key == key)
        _ = try await setup.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)

        #expect(try fixture.saved.current() != nil)
        #expect(try fixture.canOpen())
        // The old backup, its key and the damaged file are still there.
        #expect(try fixture.savedKey == key)
        #expect(try fixture.diskContents() == before)
        let folder = fixture.store.folder
        let aside = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.hasPrefix("\(FileName.config).unreadable-") }
        #expect(try aside.map { try Data(contentsOf: folder.appending(path: $0)) } == [damaged])
    }

    @Test func refusesAReadOnlyDisk() async throws {
        let disk = try TestDisk(in: scratch.url)
        let mountPoint = scratch.url.appending(path: "mounted")
        try disk.attach(at: mountPoint, isReadOnly: true)
        await #expect(throws: VolumeProblem.self) {
            try await self.fixture.setup().prepare(.folder(mountPoint))
        }
        #expect(try fixture.secrets.secret(for: SecretName.recoveryKey) == nil)
        withExtendedLifetime(disk) {}
    }

    /// The new repository would stop halfway, and then nobody could use the folder again.
    @Test func refusesAFullDiskAndLeavesNothingBehind() async throws {
        let disk = try TestDisk(in: scratch.url)
        let mountPoint = scratch.url.appending(path: "mounted")
        try disk.attach(at: mountPoint)
        try fillDisk(with: mountPoint.appending(path: "other files").path)
        for folder in [mountPoint, mountPoint.appending(path: "Backups")] {
            await #expect {
                try await self.fixture.setup().prepare(.folder(folder))
            } throws: {
                "\($0)" == SetupProblem.diskIsFull().description
            }
        }
        let left = try FileManager.default.contentsOfDirectory(atPath: mountPoint.path)
        #expect(left.filter { !$0.hasPrefix(".") } == ["other files"])

        // As the message says.
        try FileManager.default.removeItem(at: mountPoint.appending(path: "other files"))
        try await fixture.setup().prepare(.folder(mountPoint.appending(path: "Backups")))
        withExtendedLifetime(disk) {}
    }

    @Test func refusesAFolderThatCannotBeChanged() async throws {
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o500], ofItemAtPath: fixture.disk.path)
        await #expect(throws: SetupProblem.notWritable) {
            try await self.fixture.setup().prepare(.folder(self.fixture.disk))
        }
    }

    @Test func refusesTheDiskOfTheHomeFolder() async throws {
        let setup = fixture.setup(allowsAnyDisk: false)
        for path in ["home", "home/Backups", "home/Library/Caches/Backups", "disk"] {
            let folder = scratch.url.appending(path: path)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            await #expect(throws: VolumeProblem.self) { try await setup.prepare(.folder(folder)) }
        }
        #expect(try fixture.secrets.secret(for: SecretName.recoveryKey) == nil)
        let mountPoint = scratch.url.appending(path: "USB")
        let other = try MemoryDisk(at: mountPoint)
        try await setup.prepare(.folder(mountPoint))
        withExtendedLifetime(other) {}
    }

    /// A backup there would copy itself every time.
    @Test func refusesAnotherDiskInsideTheHomeFolder() async throws {
        let mountPoint = scratch.url.appending(path: "home/disk")
        let disk = try MemoryDisk(at: mountPoint)
        let setup = fixture.setup(allowsAnyDisk: false)
        for folder in [mountPoint, mountPoint.appending(path: "Backfetch")] {
            await #expect(throws: VolumeProblem.self) { try await setup.prepare(.folder(folder)) }
        }
        #expect(try fixture.secrets.secret(for: SecretName.recoveryKey) == nil)
        withExtendedLifetime(disk) {}
    }

    @Test func createsTheFolderAndLeavesNoneBehindIfItIsRefused() async throws {
        let new = fixture.disk.appending(path: "Backfetch")
        let inHome = scratch.url.appending(path: "home/Backfetch")
        await #expect(throws: VolumeProblem.self) {
            try await self.fixture.setup(allowsAnyDisk: false).prepare(.folder(inHome))
        }
        #expect(!FileManager.default.fileExists(atPath: inHome.path))
        // Only the folder itself is created, or a disk that is gone would go unnoticed.
        await #expect(throws: SetupProblem.diskIsGone) {
            try await self.fixture.setup().prepare(.folder(new.appending(path: "Mac")))
        }
        #expect(!FileManager.default.fileExists(atPath: new.path))
        try await fixture.setup().prepare(.folder(new))
        #expect(FileManager.default.fileExists(atPath: new.appending(path: "config").path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.disk.path).count == 1)
    }

    /// Whoever tidies up or deletes one of the two could harm the other.
    @Test func refusesAFolderInsideAnotherBackup() async throws {
        try scratch.createQuickRepository()
        let repository = scratch.url.appending(path: "repo")
        let files = {
            try FileManager.default.subpathsOfDirectory(atPath: repository.path).sorted()
        }
        let before = try files()
        for path in ["Backfetch", "data", "data/Backfetch"] {
            await #expect {
                try await self.fixture.setup().prepare(.folder(repository.appending(path: path)))
            } throws: {
                "\($0)".contains("inside “repo”, which already contains backups")
            }
        }
        #expect(try files() == before)
        #expect(try fixture.secrets.secret(for: SecretName.recoveryKey) == nil)

        // These two alone do not make a backup.
        try FileManager.default.createDirectory(
            at: fixture.disk.appending(path: "data"), withIntermediateDirectories: false)
        try Data().write(to: fixture.disk.appending(path: "config"))
        try await fixture.setup().prepare(.folder(fixture.disk.appending(path: "Backfetch")))
    }

    @Test func noticesAMountPointWithoutItsDisk() throws {
        let mounts = scratch.url.path
        let disk = try TestDisk(in: scratch.url)
        let mountPoint = scratch.url.appending(path: "USB")
        try disk.attach(at: mountPoint)
        #expect(try !Setup.isLeftOverMountPoint(mountPoint, mounts: mounts))
        try disk.detach()
        #expect(try Setup.isLeftOverMountPoint(mountPoint, mounts: mounts))
        #expect(try !Setup.isLeftOverMountPoint(scratch.url))
        #expect(try !Setup.isLeftOverMountPoint(URL(filePath: "/")))
    }

    /// Hangs while it creates the repository, for much longer than any test may take.
    private func hangingRestic() throws -> URL {
        try scratch.wrappedRestic(
            "case \" $* \" in *' init '*) touch '\(scratch.path(of: "hangs"))'; exec sleep 3000 ;; esac"
        )
    }

    @Test func doesNotWaitForADestinationThatHangs() async throws {
        let restic = try hangingRestic()
        await #expect(throws: RepositoryError.noAnswer(reason: nil)) {
            try await self.fixture.setup(restic: restic, limit: 2)
                .prepare(.folder(self.fixture.disk))
        }
    }

    /// The time can also run out while the repository of an earlier try is looked at.
    @Test func saysThatADestinationHangsAlsoWhenBeginningAgain() async throws {
        try await fixture.setup().prepare(.folder(fixture.disk))
        let restic = try scratch.wrappedRestic(
            "[ \"$command\" = snapshots ] && exec sleep 3000")
        await #expect(throws: RepositoryError.noAnswer(reason: nil)) {
            try await self.fixture.setup(restic: restic, limit: 5)
                .prepare(.folder(self.fixture.disk))
        }
    }

    /// Opening the folder of a disk can make macOS ask, or hang if the disk does. The limit is long, because other
    /// tests can hold up this one for minutes.
    @Test(.timeLimit(.minutes(20)))
    func doesNotWaitForAFolderThatDoesNotAnswer() async throws {
        let release = DispatchSemaphore(value: 0)
        var system = FileSystem.real
        system.openFolder = { _ in
            release.wait()
            return -1
        }
        defer { release.signal() }
        let questions = FolderQuestions(
            home: scratch.path(of: "home"), system: system, limit: 0.2)
        await #expect(throws: UnansweredFolder(path: scratch.url.path)) {
            try await self.fixture.setup(questions: questions).prepare(.folder(self.fixture.disk))
        }
        #expect(try fixture.secrets.secret(for: SecretName.recoveryKey) == nil)
    }

    @Test func canBeCancelled() async throws {
        let setup = fixture.setup(restic: try hangingRestic())
        let task = Task { try await setup.prepare(.folder(self.fixture.disk)) }
        let marker = scratch.path(of: "hangs")
        // Not in a task, because other tests can keep the threads for those busy for a long time.
        Thread.detachNewThread {
            while access(marker, F_OK) != 0 { usleep(50_000) }
            task.cancel()
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    // MARK: The key later on

    private func finish() async throws { try await fixture.finish() }

    @Test func showsTheSheetAgainOnlyToTheOwner() async throws {
        try await finish()
        let asked = Mutex(0)
        let destination = try fixture.only()
        let sheet = try await fixture.setup { asked.withLock { $0 += 1 } }
            .recoverySheet(for: destination)
        #expect(try sheet.key == fixture.savedKey)
        #expect(asked.withLock { $0 } == 1)
        await #expect(throws: OwnerNotConfirmed(reason: "no")) {
            try await self.fixture.setup { throw OwnerNotConfirmed(reason: "no") }
                .recoverySheet(for: destination)
        }
    }

    /// Without intact settings, setup begins again, but there can be backups with this key.
    @Test(arguments: ["damaged", nil])
    func aKeyFromBeforeIsOnlyForTheOwnerInSetupToo(content: String?) async throws {
        try await finish()
        let file = fixture.store.folder.appending(path: FileName.config)
        try FileManager.default.removeItem(at: file)
        if let content { try Data(content.utf8).write(to: file) }
        let other = scratch.url.appending(path: "other")
        let refused = fixture.setup { throw OwnerNotConfirmed(reason: "no") }
        try await refused.prepare(.folder(other))
        await #expect(throws: OwnerNotConfirmed(reason: "no")) {
            try await refused.newRecoverySheet()
        }
        let asked = Mutex(0)
        let setup = fixture.setup { asked.withLock { $0 += 1 } }
        try await setup.prepare(.folder(other))
        #expect(try await setup.newRecoverySheet().key == fixture.savedKey)
        #expect(asked.withLock { $0 } == 1)
    }

    @Test func aNewKeyIsShownWithoutAQuestionUntilSetupIsFinished() async throws {
        let asked = Mutex(0)
        let setup = fixture.setup { asked.withLock { $0 += 1 } }
        // Going back to choose another place changes nothing.
        for place in ["other", "disk"] {
            try await setup.prepare(.folder(scratch.url.appending(path: place)))
            _ = try await setup.newRecoverySheet()
        }
        #expect(asked.withLock { $0 } == 0)
        _ = try await setup.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        try await setup.prepare(.folder(scratch.url.appending(path: "third")))
        _ = try await setup.newRecoverySheet()
        #expect(asked.withLock { $0 } == 1)
    }

    @Test func takesTheKeyAgainWhenTheOldEntryCannotBeRead() async throws {
        try await finish()
        let key = try fixture.savedKey
        fixture.secrets.lock(SecretName.recoveryKey)
        #expect(throws: KeychainFailure.self) { try self.fixture.canOpen() }
        try await fixture.setup().enterKeysAgain(key, s3Keys: nil, for: fixture.only().id)
        #expect(try fixture.savedKey == key)
        #expect(try fixture.canOpen())
    }

    @Test func aWrongKeyReplacesNothing() async throws {
        try await finish()
        let key = try fixture.savedKey
        await #expect(throws: RepositoryError.self) {
            try await self.fixture.setup().enterKeysAgain(
                .random(), s3Keys: nil, for: self.fixture.only().id)
        }
        #expect(try fixture.savedKey == key)
    }

    @Test func aKeyForAnotherBackupReplacesNothing() async throws {
        try await finish()
        let key = try fixture.savedKey
        // The disk now holds another repository, and the typed key opens it.
        let other = RecoveryKey.random()
        try FileManager.default.removeItem(at: fixture.disk)
        var restic = scratch.restic(password: other.text)
        restic.repository = fixture.disk.path
        #expect(try restic.run(["init"], onLine: { _ in }).code == 0)
        await #expect(throws: WrongRepository.self) {
            try await self.fixture.setup().enterKeysAgain(
                other, s3Keys: nil, for: self.fixture.only().id)
        }
        #expect(try fixture.savedKey == key)
    }
}

/// Setup with servers that rclone plays.
@Suite(.ownThreads, .enabled(if: Rclone.path != nil, Rclone.missing))
struct ServerSetupTests {
    private let fixture: SetupFixture
    private var scratch: Scratch { fixture.scratch }

    init() throws {
        fixture = try SetupFixture()
        try FileManager.default.createDirectory(
            at: scratch.url.appending(path: "served"), withIntermediateDirectories: true)
    }

    @Test func setsUpAServer() async throws {
        let ours = try SSHSetup(folder: fixture.store.folder).publicKey()
        try scratch.write(ours, to: "authorized")
        let made = try runProgram(
            "/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", "host-key"],
            in: scratch.url)
        try #require(made.code == 0, "\(made.output)")
        let (server, port) = try Rclone.serve(
            "sftp", ["--key", "host-key", "--authorized-keys", "authorized", "served"],
            in: scratch.url)

        let setup = fixture.setup()
        let keys = try await setup.sshKeys(host: "127.0.0.1", port: port)
        #expect(keys.ours == ours)
        let shown = try runProgram(
            "/usr/bin/ssh-keygen", ["-l", "-f", "host-key.pub"], in: scratch.url)
        #expect(shown.output.contains(keys.server.fingerprint))

        let destination = try Destination.SFTP(
            user: "me", host: "127.0.0.1", port: port, path: "back up", hostKey: keys.server)
        try await setup.prepare(.sftp(destination))
        // Broken off, and begun again.
        let second = fixture.setup()
        try await second.prepare(.sftp(destination))
        #expect(try await second.newRecoverySheet().place.map(\.value).last == "back up")
        _ = try await second.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        #expect(try fixture.only().destination == .sftp(destination))
        #expect(try fixture.canOpen())
        withExtendedLifetime(server) {}
    }

    @Test func setsUpS3StorageAndTakesItsKeysAgain() async throws {
        let (server, port) = try Rclone.serve(
            "s3", ["--auth-key", "test-id,test-secret", "served"], in: scratch.url)
        let bucket = try Destination.S3(
            endpoint: "http://127.0.0.1:\(port)", bucket: "bucket", prefix: "back up",
            region: "eu-central-1")
        let right = S3Keys(id: "test-id", secret: "test-secret")
        let wrong = S3Keys(id: "test-id", secret: "wrong")
        let setup = fixture.setup()

        await #expect(throws: SetupProblem.self) {
            try await setup.prepare(.s3(bucket, S3Keys(id: "test-id", secret: "")))
        }
        await #expect(throws: RepositoryError.self) {
            try await setup.prepare(.s3(bucket, wrong))
        }
        #expect(try fixture.secrets.secret(for: SecretName.s3Secret) == nil)

        try await setup.prepare(.s3(bucket, right))
        let sheet = try await setup.newRecoverySheet()
        let text = "\(sheet.place) \(sheet.steps)"
        #expect(text.contains("eu-central-1"))
        #expect(!text.contains("test-secret"))
        #expect(try fixture.secrets.secret(for: SecretName.s3Secret) == nil)
        _ = try await setup.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: 7)
        let id = try fixture.only().id
        #expect(try fixture.only().sizeLimit == 7)
        // Only under the name of the destination, because another one has a login of its own.
        #expect(try fixture.secrets.secret(for: SecretName.s3Secret) == nil)
        let secrets = fixture.secrets.entries(of: id)
        #expect(try secrets.secret(for: SecretName.s3Secret) == "test-secret")
        #expect(try fixture.canOpen())

        let key = try fixture.savedKey
        await #expect(throws: (any Error).self) {
            try await setup.enterKeysAgain(key, s3Keys: wrong, for: id)
        }
        #expect(try fixture.canOpen())
        let login = [SecretName.s3KeyID, SecretName.s3Secret].map { "\($0)-\(id.uuidString)" }
        for name in login { fixture.secrets.lock(name) }
        // It cannot use a login that it cannot read.
        await #expect(throws: (any Error).self) {
            try await setup.enterKeysAgain(key, s3Keys: nil, for: id)
        }
        // Only the login, and the saved key.
        try await setup.enterKeysAgain(nil, s3Keys: right, for: id)
        #expect(try fixture.canOpen())
        // Only the key, and the saved login.
        fixture.secrets.lock(SecretName.recoveryKey)
        try await setup.enterKeysAgain(key, s3Keys: nil, for: id)
        #expect(try fixture.canOpen())
        withExtendedLifetime(server) {}
    }
}
