import BackfetchCore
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

    init() throws {
        scratch = try Scratch()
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
        _ place: Place = .first, restic: URL? = nil, questions: FolderQuestions? = nil,
        limit: TimeInterval = 120,
        allowsAnyDisk: Bool = true,
        confirmOwner: @escaping @Sendable () async throws -> Void = {}
    ) -> Setup {
        Setup(
            place: place, store: store, secrets: secrets,
            restic: restic ?? scratch.restic().executable,
            cacheDirectory: scratch.url.appending(path: "cache"),
            home: scratch.path(of: "home"), questions: questions, limit: limit,
            refuseDiskInUse: allowsAnyDisk ? { @Sendable _ in } : nil, confirmOwner: confirmOwner)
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
    func finish(_ place: Place = .first, on folder: URL? = nil) async throws {
        let setup = setup(place)
        try await setup.prepare(.folder(folder ?? disk))
        try await setup.finishSetup(keyGroups: groups(), selection: Selection(), sizeLimit: nil)
    }

    func settings() throws -> Configuration? {
        try store.read(Configuration.self, from: FileName.config)
    }

    /// Whether a backup could open the repository with what is saved.
    func canOpen() throws -> Bool {
        let connection = Connection(
            store: store, secrets: secrets, restic: scratch.restic().executable,
            cacheDirectory: scratch.url.appending(path: "cache"))
        return try connection.repository(for: #require(try settings())) != nil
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
        let sheet = try await setup.recoverySheet(forSetup: true)
        #expect(try sheet.key == fixture.savedKey)
        #expect(sheet.place.map(\.value).allSatisfy { $0.hasSuffix("/disk") })
        #expect(try fixture.settings() == nil)

        // From an earlier setup or another Mac.
        var old = Status()
        old.record(.init(start: .now, end: .now, outcome: .complete(vanished: [])))
        try fixture.store.write(old, to: FileName.status)
        let selection = Selection(scope: .everything)
        try await setup.finishSetup(
            keyGroups: fixture.groups(), selection: selection, sizeLimit: nil)

        let settings = try #require(try fixture.settings())
        #expect(settings.selection == selection)
        #expect(settings.host == (try ThisMac.id()))
        #expect(try fixture.store.read(Status.self, from: FileName.status) == nil)
        #expect(try fixture.canOpen())
    }

    /// The disk can be lost, damaged or too small.
    @Test func thePlaceCanBeChangedLater() async throws {
        try await finish()
        var old = try #require(try fixture.settings())
        old.selection = Selection(scope: .everything)
        old.opensAtLogin = false
        // As if it had been a server.
        old.sizeLimit = 5
        // The new place gets backups.
        old.isTurnedOff = true
        try fixture.store.write(old, to: FileName.config)
        var status = Status()
        status.record(.init(start: .now, end: .now, outcome: .complete(vanished: [])))
        try fixture.store.write(status, to: FileName.status)
        let key = try fixture.savedKey
        let before = try fixture.diskContents()

        // Not the place in use, although its repository is still empty.
        await #expect(throws: RepositoryError.alreadyExists) {
            try await self.fixture.setup().prepare(.folder(self.fixture.disk))
        }
        let asked = Mutex(0)
        let setup = fixture.setup { asked.withLock { $0 += 1 } }
        let new = scratch.url.appending(path: "new")
        try await setup.prepare(.folder(new))
        // The key is only shown to the owner, also here.
        let sheet = try await setup.recoverySheet(forSetup: true)
        #expect(asked.withLock { $0 } == 1)
        #expect(sheet.key == key && sheet.place.allSatisfy { $0.value.hasSuffix("/new") })
        let current = try await setup.recoverySheet(forSetup: false)
        #expect(current.place.allSatisfy { $0.value.hasSuffix("/disk") })
        await #expect(throws: RecoveryKey.WrongGroups.self) {
            try await setup.finishSetup(keyGroups: [1: "a"], selection: Selection(), sizeLimit: nil)
        }
        // Until the end, the backups go on as before.
        #expect(try fixture.settings() == old && fixture.canOpen())
        #expect(try fixture.store.read(Status.self, from: FileName.status) == status)

        try await setup.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: 7)
        let settings = try #require(try fixture.settings())
        // A disk has none.
        #expect(settings.sizeLimit == nil)
        #expect(
            settings.repositoryID != old.repositoryID && settings.destination != old.destination)
        #expect(settings.selection == old.selection && settings.opensAtLogin == false)
        #expect(settings.isTurnedOff == nil)
        #expect(try fixture.store.read(Status.self, from: FileName.status) == nil)
        #expect(try fixture.canOpen() && fixture.savedKey == key)
        #expect(try fixture.diskContents() == before)
    }

    /// Every backup to the new place would fail, and the printed sheet would be wrong.
    @Test func doesNotFinishWithAKeyThatDoesNotOpenTheNewPlace() async throws {
        try await finish()
        let old = try fixture.settings()
        let key = try fixture.savedKey
        try fixture.secrets.remove(SecretName.recoveryKey)
        let setup = fixture.setup()
        try await setup.prepare(.folder(scratch.url.appending(path: "new")))
        try await setup.enterKeysAgain(key, s3Keys: nil)
        let groups = try fixture.groups()
        await #expect(throws: RepositoryError.self) {
            try await setup.finishSetup(keyGroups: groups, selection: Selection(), sizeLimit: nil)
        }
        #expect(try fixture.settings() == old && fixture.canOpen())
    }

    /// Whoever can type a key could otherwise see it again without being asked.
    @Test func onlyTheKeyThatThisSetupHasMadeIsShownWithoutAsking() async throws {
        try await finish()
        let old = try fixture.savedKey
        try fixture.secrets.remove(SecretName.recoveryKey)
        let asked = Mutex(0)
        let setup = fixture.setup { asked.withLock { $0 += 1 } }
        try await setup.prepare(.folder(scratch.url.appending(path: "new")))
        #expect(try await setup.recoverySheet(forSetup: true).key != old)
        #expect(asked.withLock { $0 } == 0)
        try await setup.enterKeysAgain(old, s3Keys: nil)
        #expect(try await setup.recoverySheet(forSetup: true).key == old)
        #expect(asked.withLock { $0 } == 1)
        // In the settings, always.
        #expect(try await setup.recoverySheet(forSetup: false).key == old)
        #expect(asked.withLock { $0 } == 2)
    }

    /// Whoever prints that sheet and throws the old one away could never open the old backups again.
    @Test(arguments: [false, true])
    func theSettingsNeverShowAKeyThatDoesNotFit(isAppRestarted: Bool) async throws {
        try await finish()
        let old = try fixture.savedKey
        try fixture.secrets.remove(SecretName.recoveryKey)
        let first = fixture.setup()
        try await first.prepare(.folder(scratch.url.appending(path: "new")))
        let setup = isAppRestarted ? fixture.setup() : first
        #expect(try fixture.savedKey != old)
        await #expect(throws: SetupProblem.savedKeyDoesNotFit) {
            try await setup.recoverySheet(forSetup: false)
        }
        try await setup.enterKeysAgain(old, s3Keys: nil)
        #expect(try await setup.recoverySheet(forSetup: false).key == old)
    }

    /// Either way, the place in the settings would get a key that does not open it.
    @Test(arguments: [true, false])
    func aKeyThatIsEnteredWhileSetupEndsNeverGoesToTheWrongPlace(isSetupFirst: Bool) async throws {
        try await finish()
        let old = (settings: try fixture.settings(), key: try fixture.savedKey)
        try fixture.secrets.remove(SecretName.recoveryKey)
        let (wait, began) = (scratch.path(of: "wait"), scratch.path(of: "began"))
        let slow = try scratch.wrappedRestic(
            "while [ -e '\(wait)' ]; do touch '\(began)'; sleep 0.05; done")
        let setup = fixture.setup(restic: isSetupFirst ? nil : slow)
        try await setup.prepare(.folder(scratch.url.appending(path: "new")))
        let new = try fixture.savedKey
        let groups = try fixture.groups()
        let other = fixture.setup(restic: isSetupFirst ? slow : nil)
        let finish = { @Sendable in
            try await setup.finishSetup(keyGroups: groups, selection: Selection(), sizeLimit: nil)
        }
        let enter = { @Sendable in try await other.enterKeysAgain(old.key, s3Keys: nil) }

        try scratch.write("", to: "wait")
        let late = Task { try await isSetupFirst ? enter() : finish() }
        let limit = ContinuousClock.now + .seconds(20)
        while !FileManager.default.fileExists(atPath: began), ContinuousClock.now < limit {
            try await Task.sleep(for: .milliseconds(20))
        }
        try await (isSetupFirst ? finish() : enter())
        try FileManager.default.removeItem(atPath: wait)
        await #expect(throws: SetupProblem.changedMeanwhile) { try await late.value }
        #expect(try fixture.canOpen())
        #expect(try fixture.savedKey == (isSetupFirst ? new : old.key))
        #expect(try (fixture.settings() == old.settings) == !isSetupFirst)
    }

    @Test func anotherChangeOfTheSettingsDoesNotUndoTheNewPlace() async throws {
        try await finish()
        let old = try fixture.settings()
        let setup = fixture.setup()
        try await setup.prepare(.folder(scratch.url.appending(path: "new")))
        let groups = try fixture.groups()
        let (began, isFinished) = (DispatchSemaphore(value: 0), DispatchSemaphore(value: 0))
        let saved = SavedSettings(store: fixture.store, place: .first)
        async let change: Void = onOwnThread { _ in
            try saved.change {
                began.signal()
                // It has to wait for this, so this ends only with the time limit.
                #expect(isFinished.wait(timeout: .now() + 3) == .timedOut)
                $0.opensAtLogin = false
            }
        }
        try #require(await waits(for: began))
        try await setup.finishSetup(keyGroups: groups, selection: Selection(), sizeLimit: nil)
        isFinished.signal()
        try await change
        let settings = try #require(try fixture.settings())
        #expect(settings.destination != old?.destination && settings.opensAtLogin == false)
        #expect(try fixture.canOpen())
    }

    @Test func addsUpTheFilesThatWouldBeBackedUp() async throws {
        let questions = FolderQuestions(home: scratch.path(of: "home"), system: .standIn)
        let setup = fixture.setup(questions: questions)
        #expect(try await setup.filesSize(Selection()) == 0)
        try scratch.write("12345", to: "home/Documents/a")
        try scratch.write("not counted", to: "home/Library/Caches/a")
        try scratch.write("123", to: "home/Library/Mail/a")
        // "content", only in iCloud and therefore without space on the disk.
        try scratch.createICloudOnlyFile("home/Library/Mobile Documents/a")
        // Called large, but nearly empty.
        let sparse = scratch.path(of: "home/disk.img")
        try #require(FileManager.default.createFile(atPath: sparse, contents: nil))
        try #require(truncate(sparse, 400_000_000_000) == 0)
        #expect(try await setup.filesSize(Selection()) == 12)
        #expect(try await setup.filesSize(Selection(scope: .everything)) == 15)
        var selection = Selection()
        try selection.leaveOut(scratch.path(of: "home/Documents"), home: scratch.path(of: "home"))
        #expect(try await setup.filesSize(selection) == 7)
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
        _ = try await setup.recoverySheet(forSetup: true)
        try await setup.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        #expect(try fixture.settings() != nil)
    }

    @Test func doesNotFinishWhileABackupHoldsTheLock() async throws {
        let setup = fixture.setup()
        try await setup.prepare(.folder(fixture.disk))
        let groups = try fixture.groups()
        let held = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let store = fixture.store
        Thread.detachNewThread {
            try? BackupLock.run(in: store) {
                held.signal()
                release.wait()
            }
        }
        try #require(await waits(for: held))
        await #expect(throws: BackupLock.Busy.self) {
            try await setup.finishSetup(keyGroups: groups, selection: Selection(), sizeLimit: nil)
        }
        #expect(try fixture.settings() == nil)
        release.signal()
    }

    private func waits(for semaphore: DispatchSemaphore) async throws -> Bool {
        try await onOwnThread { _ in semaphore.wait(timeout: .now() + 10) == .success }
    }

    @Test func nothingWorksBeforeADestinationIsChosen() async throws {
        let setup = fixture.setup()
        await #expect(throws: SetupProblem.noDestination) {
            try await setup.recoverySheet(forSetup: true)
        }
        await #expect(throws: SetupProblem.noDestination) {
            try await setup.finishSetup(keyGroups: [:], selection: Selection(), sizeLimit: nil)
        }
        await #expect(throws: NotSetUp.self) {
            try await setup.enterKeysAgain(.random(), s3Keys: nil)
        }
        // After a destination that failed, not even the one before it counts.
        try await setup.prepare(.folder(fixture.disk))
        await #expect(throws: SetupProblem.self) {
            try await setup.prepare(.folder(self.scratch.url.appending(path: "gone/Backfetch")))
        }
        await #expect(throws: SetupProblem.noDestination) {
            try await setup.recoverySheet(forSetup: true)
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
        if step == .afterTheSheet { _ = try await first.recoverySheet(forSetup: true) }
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
        #expect(try await second.recoverySheet(forSetup: true).key == key)
        try await second.finishSetup(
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
        // Without settings, there is no such button.
        #expect(error?.description.contains("in Settings") == false)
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
        try await first.finishSetup(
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
        try await setup.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        let settings = try #require(try fixture.settings())
        #expect(settings.host == (try ThisMac.id()))
        #expect(settings.repositoryID != copied.repositoryID)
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

        #expect(throws: DamagedSettings()) { try self.fixture.setup().finishedSettings() }
        await #expect(throws: RepositoryError.alreadyExists) {
            try await self.fixture.setup().prepare(.folder(self.fixture.disk))
        }
        let other = scratch.url.appending(path: "other")
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        // Broken off once.
        try await fixture.setup().prepare(.folder(other))
        #expect(throws: DamagedSettings()) { try self.fixture.setup().finishedSettings() }
        let setup = fixture.setup()
        try await setup.prepare(.folder(other))
        #expect(try await setup.recoverySheet(forSetup: true).key == key)
        try await setup.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)

        #expect(try setup.finishedSettings() != nil)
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
        // The same for the second place.
        try await finish()
        let second = fixture.setup(.second, allowsAnyDisk: false)
        await #expect(throws: VolumeProblem.self) { try await second.prepare(.folder(mountPoint)) }
        #expect(try fixture.secrets.secret(for: "second-recovery-key") == nil)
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
        await #expect(throws: UnansweredFolders(paths: [scratch.url.path])) {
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
        let sheet = try await fixture.setup { asked.withLock { $0 += 1 } }.recoverySheet(
            forSetup: false)
        #expect(try sheet.key == fixture.savedKey)
        #expect(asked.withLock { $0 } == 1)
        await #expect(throws: OwnerNotConfirmed(reason: "no")) {
            try await self.fixture.setup { throw OwnerNotConfirmed(reason: "no") }.recoverySheet(
                forSetup: false)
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
            try await refused.recoverySheet(forSetup: true)
        }
        let asked = Mutex(0)
        let setup = fixture.setup { asked.withLock { $0 += 1 } }
        try await setup.prepare(.folder(other))
        #expect(try await setup.recoverySheet(forSetup: true).key == fixture.savedKey)
        #expect(asked.withLock { $0 } == 1)
    }

    @Test func aNewKeyIsShownWithoutAQuestionUntilSetupIsFinished() async throws {
        let asked = Mutex(0)
        let setup = fixture.setup { asked.withLock { $0 += 1 } }
        // Going back to choose another place changes nothing.
        for place in ["other", "disk"] {
            try await setup.prepare(.folder(scratch.url.appending(path: place)))
            _ = try await setup.recoverySheet(forSetup: true)
        }
        #expect(asked.withLock { $0 } == 0)
        try await setup.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        try await setup.prepare(.folder(scratch.url.appending(path: "third")))
        _ = try await setup.recoverySheet(forSetup: true)
        #expect(asked.withLock { $0 } == 1)
    }

    @Test func takesTheKeyAgainWhenTheOldEntryCannotBeRead() async throws {
        try await finish()
        let key = try fixture.savedKey
        fixture.secrets.lock(SecretName.recoveryKey)
        #expect(throws: KeychainFailure.self) { try self.fixture.canOpen() }
        try await fixture.setup().enterKeysAgain(key, s3Keys: nil)
        #expect(try fixture.savedKey == key)
        #expect(try fixture.canOpen())
    }

    @Test func aWrongKeyReplacesNothing() async throws {
        try await finish()
        let key = try fixture.savedKey
        await #expect(throws: RepositoryError.self) {
            try await self.fixture.setup().enterKeysAgain(.random(), s3Keys: nil)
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
            try await self.fixture.setup().enterKeysAgain(other, s3Keys: nil)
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
        let made = try runForDestinationTest(
            "/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", "host-key"],
            in: scratch.url)
        try #require(made.code == 0, "\(made.output)")
        let (server, port) = try Rclone.serve(
            "sftp", ["--key", "host-key", "--authorized-keys", "authorized", "served"],
            in: scratch.url)

        let setup = fixture.setup()
        let keys = try await setup.sshKeys(host: "127.0.0.1", port: port)
        #expect(keys.ours == ours)
        let shown = try runForDestinationTest(
            "/usr/bin/ssh-keygen", ["-l", "-f", "host-key.pub"], in: scratch.url)
        #expect(shown.output.contains(keys.server.fingerprint))

        let destination = try Destination.SFTP(
            user: "me", host: "127.0.0.1", port: port, path: "back up", hostKey: keys.server)
        try await setup.prepare(.sftp(destination))
        // Broken off, and begun again.
        let second = fixture.setup()
        try await second.prepare(.sftp(destination))
        #expect(try await second.recoverySheet(forSetup: true).place.map(\.value).last == "back up")
        try await second.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        #expect(try fixture.settings()?.destination == .sftp(destination))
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

        // Left over from an earlier try.
        try fixture.secrets.add("old", for: SecretName.s3Secret)
        try await setup.prepare(.s3(bucket, right))
        let sheet = try await setup.recoverySheet(forSetup: true)
        let text = "\(sheet.place) \(sheet.steps)"
        #expect(text.contains("eu-central-1"))
        #expect(!text.contains("test-secret"))
        // Backups in another place may still need the old ones.
        #expect(try fixture.secrets.secret(for: SecretName.s3Secret) == "old")
        try await setup.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: 7)
        #expect(try fixture.settings()?.sizeLimit == 7)
        #expect(try fixture.canOpen())

        let key = try fixture.savedKey
        for keys in [nil, wrong] {
            await #expect(throws: (any Error).self) {
                try await setup.enterKeysAgain(key, s3Keys: keys)
            }
        }
        #expect(try fixture.canOpen())
        fixture.secrets.lock(SecretName.recoveryKey, SecretName.s3KeyID, SecretName.s3Secret)
        try await setup.enterKeysAgain(key, s3Keys: right)
        #expect(try fixture.canOpen())
        withExtendedLifetime(server) {}
    }
}
