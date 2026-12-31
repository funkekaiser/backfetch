import BackfetchCore
import Foundation
import Synchronization

@testable import Backfetch

/// A backend that notes the calls and does what the test says. Unless told otherwise, it has one destination as soon
/// as it is set up. It is also used as the backups of one.
actor TestBackend: Backend, StoredBackups {
    struct Failure: Error, CustomStringConvertible {
        var description = "It did not work."
    }

    enum Call: Equatable {
        case backUpNow
        case stop
        case repair
        case repairSharedParts
        case turnOff
        case turnOn
        case prepare(NewDestination)
        case askForFolders
        case newRecoverySheet
        case recoverySheet
        case filesSize(Selection)
        case finishSetup([Int: String], Selection, sizeLimit: Int64?)
        case setSizeLimit(Int64)
        case change(Selection)
        case enterKeyAgain(RecoveryKey)
        case changeLogin(NewLogin, RecoveryKey?)
        case openExisting(NewDestination)
        case restore([String], String, URL)
        case setOpensAtLogin(Bool)
        case remove(UUID)
        case mountBackups
        case removeOldVolumes
    }

    /// Everything but the hourly repair of the jobs, which tests of it find in ``allCalls``.
    var calls: [Call] { allCalls.map(\.call).filter { $0 != .repair && $0 != .repairSharedParts } }
    /// With the destination that it was for, if it was for one.
    private(set) var allCalls: [(call: Call, id: UUID?)] = []
    private var damagedSettings: DamagedSettings?
    private var cannotReadSettings = false
    private var hasDamagedBackup = false
    /// How things are at each destination that has no state of its own.
    private var state: Result<Situation, any Error> = .success(.notSetUp)
    private var states: [UUID: Result<Situation, any Error>] = [:]
    var access: [FolderAccess] = []
    var configuration: BackupSettings?
    var restoreResult: Result<RestoreResult, any Error> = .success(.complete)
    var isFailing = false
    /// The destinations for which every call fails.
    private var failing: Set<UUID> = []
    /// Why macOS does not start the backups, for all of them.
    private var jobProblem: (any Error)?
    private var jobProblems: [UUID: any Error] = [:]
    private var sharedProblem: (any Error)?
    /// Whether macOS asks about a folder and nobody answers.
    var isWaitingForAnswer = false
    /// How many bytes the files take up, or nil if that cannot be found out.
    var filesSize: Int64? = 2_500_000_000
    /// The largest folders in it.
    var folderSizes: [FilesSize.Folder] = []
    var unmeasured: [String] = []
    /// How much fits on the disk.
    var room: Int64? = 1_000_000_000_000
    /// Whether adding up the sizes takes for ever.
    var isMeasuringForEver = false
    /// Whether macOS asks for Touch ID and nobody answers.
    var isWaitingForOwner = false
    let key = RecoveryKey.random()
    var reminder: SheetReminder?
    var cannotSaveReminder = false

    /// A folder that one backup does not have.
    private var missingFolder: (path: String, snapshot: String)?
    private var hasNoDisk = false
    private var isRestoringForEver = false

    /// Whoever has read the settings next has to wait.
    private var isNextReaderHeld = false
    private var heldReader: CheckedContinuation<Void, Never>?
    var isHoldingReader: Bool { heldReader != nil }
    func holdNextReader() { isNextReaderHeld = true }
    func releaseReader() {
        heldReader?.resume()
        heldReader = nil
    }

    init() {}

    /// Has the first ones of the made-up destinations.
    init(destinations count: Int) throws {
        configuration = try .madeUp(DemoData.destinations(count))
    }

    func set(missingFolder path: String, in snapshot: String) { missingFolder = (path, snapshot) }
    func set(hasNoDisk: Bool) { self.hasNoDisk = hasNoDisk }
    func set(isRestoringForEver: Bool) { self.isRestoringForEver = isRestoringForEver }
    func set(_ reminder: SheetReminder?) { self.reminder = reminder }
    func set(cannotSaveReminder: Bool) { self.cannotSaveReminder = cannotSaveReminder }
    func set(_ situation: Situation) { state = .success(situation) }
    func set(_ situation: Situation, for id: UUID) { states[id] = .success(situation) }
    func failToRead(_ error: any Error = UnreadableStatus(reason: "It did not work.")) {
        state = .failure(error)
    }
    func set(cannotReadSettings: Bool) { self.cannotReadSettings = cannotReadSettings }
    func set(access: [FolderAccess]) { self.access = access }
    func set(isFailing: Bool) { self.isFailing = isFailing }
    func set(failing: Set<UUID>) { self.failing = failing }
    func set(jobProblem: (any Error)?) { self.jobProblem = jobProblem }
    func set(jobProblem: (any Error)?, for id: UUID) { jobProblems[id] = jobProblem }
    func set(sharedProblem: (any Error)?) { self.sharedProblem = sharedProblem }
    func set(isWaitingForAnswer: Bool) { self.isWaitingForAnswer = isWaitingForAnswer }
    func set(filesSize: Int64?) { self.filesSize = filesSize }
    func set(folderSizes: [FilesSize.Folder]) { self.folderSizes = folderSizes }
    func set(unmeasured: [String]) { self.unmeasured = unmeasured }
    func set(room: Int64?) { self.room = room }
    func set(isMeasuringForEver: Bool) { self.isMeasuringForEver = isMeasuringForEver }
    func set(isWaitingForOwner: Bool) { self.isWaitingForOwner = isWaitingForOwner }
    func damageSettings() { damagedSettings = DamagedSettings() }
    func damageABackup() { hasDamagedBackup = true }
    func set(_ configuration: BackupSettings?) { self.configuration = configuration }
    func set(_ result: Result<RestoreResult, Failure>) { restoreResult = result.mapError { $0 } }
    func failToRestore(_ error: any Error) { restoreResult = .failure(error) }
    func calls(for id: UUID) -> [Call] { allCalls.filter { $0.id == id }.map(\.call) }

    func note(_ call: Call, for id: UUID? = nil) throws {
        allCalls.append((call, id))
        if isFailing { throw Failure() }
        if let id, failing.contains(id) { throw Failure() }
    }

    // MARK: Settings

    func settings() throws -> BackupSettings? {
        if let damagedSettings { throw damagedSettings }
        if cannotReadSettings { throw Failure() }
        if configuration == nil {
            if case .success(.notSetUp) = state { return nil }
            configuration = try .madeUp(DemoData.destinations(1))
        }
        return configuration
    }
    func destination(_ id: UUID) async -> any DestinationBackend {
        if isNextReaderHeld {
            isNextReaderHeld = false
            await withCheckedContinuation { heldReader = $0 }
        }
        return TestDestination(id: id, backend: self)
    }
    func change(_ selection: Selection) throws {
        try note(.change(selection))
        configuration?.selection = selection
    }
    func setOpensAtLogin(_ isOn: Bool) throws {
        try note(.setOpensAtLogin(isOn))
        configuration?.opensAtLogin = isOn
    }
    func turnOff() throws { try turn(off: true) }
    func turnOn() throws { try turn(off: false) }
    /// With a `jobProblem`, the choice is saved, but launchd refuses.
    private func turn(off isOff: Bool) throws {
        try note(isOff ? .turnOff : .turnOn)
        _ = try settings()
        configuration?.isTurnedOff = isOff ? true : nil
        if let jobProblem { throw jobProblem }
    }
    func repairSharedParts() throws {
        try note(.repairSharedParts)
        if let damagedSettings { throw damagedSettings }
        if let sharedProblem { throw sharedProblem }
    }
    private var isRemovingForever = false
    func set(isRemovingForever: Bool) { self.isRemovingForever = isRemovingForever }
    func remove(_ id: UUID) async throws {
        try note(.remove(id), for: id)
        // Like a running backup that takes its time to stop.
        while isRemovingForever { try await Task.sleep(for: .milliseconds(5)) }
        configuration?.remove(id)
    }

    // MARK: Setup

    /// Instead of the one that belongs to the address.
    private var hostKey: SSHHostKey?
    func set(hostKey: SSHHostKey) { self.hostKey = hostKey }
    func sshKeys(host: String, port: Int) throws -> SSHKeys {
        if isFailing { throw Failure() }
        return SSHKeys(
            ours: sshKey(),
            server: try hostKey ?? DemoData.hostKey(host == DemoData.otherServer ? 8 : 7))
    }
    func sshKey() -> String { "ssh-ed25519 ours" }
    func prepare(_ destination: NewDestination) throws { try note(.prepare(destination)) }
    /// In place of the file, which stays when the app is opened again.
    private var savedChoice: Selection?
    func set(unfinishedChoice: Selection?) { savedChoice = unfinishedChoice }
    func unfinishedChoice() -> Selection? { savedChoice }
    func saveUnfinishedChoice(_ selection: Selection) throws {
        if isFailing { throw Failure() }
        savedChoice = selection
    }
    func askForFolders(_ parts: Set<Selection.Part>) async throws -> [FolderAccess] {
        try note(.askForFolders)
        if isWaitingForAnswer { try await Task.sleep(for: .seconds(600)) }
        return access
    }
    func newRecoverySheet() async throws -> RecoverySheet {
        try note(.newRecoverySheet)
        return try await sheet()
    }
    fileprivate func sheet() async throws -> RecoverySheet {
        if isWaitingForOwner { try await Task.sleep(for: .seconds(600)) }
        return RecoverySheet(folder: "/Volumes/Disk/Backup", key: key)
    }
    func filesSize(_ selection: Selection) async throws -> FilesSize {
        try note(.filesSize(selection))
        if isMeasuringForEver { try await Task.sleep(for: .seconds(600)) }
        guard let filesSize else { throw Failure() }
        return FilesSize(
            selection: selection, bytes: filesSize,
            folders: folderSizes.filter { !selection.leftOut.contains($0.path) },
            unmeasured: unmeasured)
    }
    func roomOnDisk() throws -> Int64? {
        if isFailing { throw Failure() }
        return room
    }
    func sheetReminder() -> SheetReminder? { reminder }
    func save(_ reminder: SheetReminder) throws {
        if cannotSaveReminder { throw Failure() }
        self.reminder = reminder
    }
    func finishSetup(
        keyGroups: [Int: String], selection: Selection, sizeLimit: Int64?
    ) throws -> UUID {
        try note(.finishSetup(keyGroups, selection, sizeLimit: sizeLimit))
        try key.confirm(keyGroups)
        let id = UUID()
        if let jobProblem { throw HourlyBackupsOff(reason: "\(jobProblem)", destination: id) }
        return id
    }
    func openExisting(_ place: NewDestination, key: RecoveryKey) throws -> any StoredBackups {
        try note(.openExisting(place))
        guard key == self.key else { throw Failure() }
        return self
    }

    // MARK: One destination

    fileprivate func situation(of id: UUID) throws -> Situation {
        if let damagedSettings { throw damagedSettings }
        if cannotReadSettings { throw Failure() }
        return try (states[id] ?? state).get()
    }
    fileprivate func repairJob(of id: UUID) throws {
        try note(.repair, for: id)
        if let damagedSettings { throw damagedSettings }
        if let problem = jobProblems[id] ?? jobProblem { throw problem }
    }
    private var isTryingLoginForEver = false
    func set(isTryingLoginForEver: Bool) { self.isTryingLoginForEver = isTryingLoginForEver }
    private var isSavingLogin = false
    /// As at the last moment, when cancelling is too late.
    func set(isSavingLogin: Bool) { self.isSavingLogin = isSavingLogin }
    fileprivate func changeLogin(of id: UUID, to login: NewLogin, key: RecoveryKey?) async throws {
        try note(.changeLogin(login, key), for: id)
        while isTryingLoginForEver { try await Task.sleep(for: .milliseconds(5)) }
        while isSavingLogin { await Task.yield() }
        guard case .sftp(let server) = login else { return }
        configuration?.changeLogin(of: id, to: .sftp(server), isInSecondPlace: false)
    }
    fileprivate func setSizeLimit(_ bytes: Int64, of id: UUID) throws {
        try note(.setSizeLimit(bytes), for: id)
        configuration?.setSizeLimit(bytes, of: id)
    }

    // MARK: Browsing

    /// The next volume, or why there is none.
    private var volume: Result<TestVolume, any Error> = .success(TestVolume())
    private var isMountingForEver = false
    func set(_ volume: Result<TestVolume, any Error>) { self.volume = volume }
    func set(isMountingForEver: Bool) { self.isMountingForEver = isMountingForEver }
    func logFile() throws -> URL {
        if isFailing { throw Failure() }
        return URL(filePath: "/log.txt")
    }
    func removeOldVolumes() { try? note(.removeOldVolumes) }
    fileprivate func mountBackups(of id: UUID) async throws -> any MountedBackups {
        try note(.mountBackups, for: id)
        // Like a disk that does not wake up: a cancelled call takes a while too, and can still bring a volume.
        while isMountingForEver { try? await Task.sleep(for: .milliseconds(10)) }
        return try volume.get()
    }

    // MARK: Backups to restore from

    func snapshots() throws -> [Snapshot] {
        if hasNoDisk { throw DestinationNotConnected() }
        let snapshots = DemoData.snapshots(now: Date())
        if hasDamagedBackup { throw UnreadableBackups(others: snapshots) }
        return snapshots
    }
    func files(in snapshotID: String, folder: String) throws -> [BackedUpItem] {
        if let missingFolder, missingFolder == (folder, snapshotID) {
            throw RestoreError.notInSnapshot([folder])
        }
        return DemoData.files(in: folder, now: Date())
    }
    func versions(
        of path: String, in snapshots: [Snapshot],
        onProgress: @escaping @Sendable (SearchProgress) -> Void
    ) throws -> FileVersions {
        if isFailing { throw Failure() }
        return DemoData.versions(of: path, in: snapshots)
    }
    func restore(
        _ paths: [String], from snapshotID: String, into folder: URL,
        onProgress: @escaping @Sendable (RestoreProgress) -> Void
    ) async throws -> RestoreResult {
        while isRestoringForEver { try await Task.sleep(for: .milliseconds(5)) }
        try note(.restore(paths, snapshotID, folder))
        return try restoreResult.get()
    }
}

/// One destination of a ``TestBackend``.
struct TestDestination: DestinationBackend {
    let id: UUID
    let backend: TestBackend

    func situation() async throws -> Situation { try await backend.situation(of: id) }
    func backUpNow() async throws { try await backend.note(.backUpNow, for: id) }
    func stop() async throws { try await backend.note(.stop, for: id) }
    func repairBackgroundJob() async throws { try await backend.repairJob(of: id) }
    func setSizeLimit(_ bytes: Int64) async throws {
        try await backend.setSizeLimit(bytes, of: id)
    }
    func recoverySheet() async throws -> RecoverySheet {
        try await backend.note(.recoverySheet, for: id)
        return try await backend.sheet()
    }
    func enterKeyAgain(_ key: RecoveryKey) async throws {
        try await backend.note(.enterKeyAgain(key), for: id)
    }
    func changeLogin(to login: NewLogin, key: RecoveryKey?) async throws {
        try await backend.changeLogin(of: id, to: login, key: key)
    }
    func mountBackups() async throws -> any MountedBackups {
        try await backend.mountBackups(of: id)
    }
    func snapshots() async throws -> [Snapshot] { try await backend.snapshots() }
    func files(in snapshotID: String, folder: String) async throws -> [BackedUpItem] {
        try await backend.files(in: snapshotID, folder: folder)
    }
    func versions(
        of path: String, in snapshots: [Snapshot],
        onProgress: @escaping @Sendable (SearchProgress) -> Void
    ) async throws -> FileVersions {
        try await backend.versions(of: path, in: snapshots, onProgress: onProgress)
    }
    func restore(
        _ paths: [String], from snapshotID: String, into folder: URL,
        onProgress: @escaping @Sendable (RestoreProgress) -> Void
    ) async throws -> RestoreResult {
        try await backend.restore(paths, from: snapshotID, into: folder, onProgress: onProgress)
    }
}

/// A volume that is not really there.
final class TestVolume: MountedBackups {
    private let state = Mutex<(isThere: Bool, isInUse: Bool, isForced: Bool)>((true, false, false))
    private let place = URL(filePath: "/Volumes/Backups on \(UUID().uuidString)")
    let areSomeDamaged: Bool

    init(areSomeDamaged: Bool = false) { self.areSomeDamaged = areSomeDamaged }

    var folder: URL? { state.withLock { $0.isThere } ? place : nil }
    /// Whether it was removed without asking whether a program uses it.
    var isForced: Bool { state.withLock { $0.isForced } }
    func set(isInUse: Bool) { state.withLock { $0.isInUse = isInUse } }
    /// Like macOS while a program reads from it.
    private let isBusy = Mutex(false)
    func set(isBusy: Bool) { self.isBusy.withLock { $0 = isBusy } }
    func eject() async throws {
        while isBusy.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(5)) }
        try ejectNow()
    }
    func ejectNow() throws {
        try state.withLock {
            if $0.isInUse { throw BackupsInUse(volume: "Backups on Disk", program: "Preview") }
            $0.isThere = false
        }
    }
    func stop() { state.withLock { ($0.isThere, $0.isForced) = (false, true) } }
}

extension BackupSettings {
    /// With these destinations, and with something left out.
    static func madeUp(_ destinations: [SavedDestination]) throws -> BackupSettings {
        var settings = BackupSettings(host: "test", selection: try DemoData.selection())
        for destination in destinations { settings.add(destination) }
        return settings
    }
}

extension AppModel {
    /// For tests with one destination.
    var one: DestinationModel { destinations[0] }

    /// Ends the setup of the only destination.
    func setupFinished(jobProblem: Explanation?) async {
        await refresh()
        await added(one.id, jobProblem: jobProblem)
        stopWatching()
    }
}

/// A Mac that notes what it was asked for.
@MainActor
final class TestMac: Mac {
    let home: String
    let reducesMotion = true
    var folder: URL? = URL(filePath: "/Volumes/Disk", directoryHint: .isDirectory)
    /// What is chosen to be left out.
    var items: [URL] = []
    /// What happens while the panel is open.
    var onPick: () -> Void = {}
    var doesPrint = true
    var secrets: [String] = []
    var copied: [String] = []
    var notices: [Notice] = []
    var inFinder: [URL] = []
    /// Folders with a window of their own.
    var openedInFinder: [URL] = []
    var openedDocuments: [URL] = []
    var isAskedToNotify = false
    var allowsNotifications = true

    init(home: String = DemoData.home) { self.home = home }

    func offer(_ service: FinderService) {}
    func pickFolder(message: String, button: String) -> URL? {
        onPick()
        return folder
    }
    func pickItems(message: String, button: String) -> [URL] { items }
    func showInFinder(_ urls: [URL]) { inFinder = urls }
    func openInFinder(_ folder: URL) { openedInFinder.append(folder) }
    func openDocument(_ file: URL) { openedDocuments.append(file) }
    func openFullDiskAccess() {}
    func openNotificationSettings() {}
    func print(_ sheet: RecoverySheet) -> Bool { doesPrint }
    func copy(_ text: String, isSecret: Bool) {
        if isSecret { secrets.append(text) } else { copied.append(text) }
    }
    func mayNotify() async -> Bool { allowsNotifications }
    func askToNotify() async { isAskedToNotify = true }
    func notify(_ notice: Notice) async { notices.append(notice) }
}

extension Status {
    /// The status after these attempts, each with the time when it started.
    static func after(_ attempts: (Date, Outcome)...) -> Status {
        var status = Status()
        for (start, outcome) in attempts {
            status.record(.init(start: start, end: start + 60, outcome: outcome))
        }
        return status
    }
}
