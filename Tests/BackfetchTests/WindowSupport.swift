import BackfetchCore
import Foundation

@testable import Backfetch

/// A backend that notes the calls and does what the test says.
actor TestBackend: PlaceBackend {
    struct Failure: Error, CustomStringConvertible {
        var description = "It did not work."
    }

    enum Call: Equatable {
        case backUpNow
        case stop
        case repair
        case turnOff
        case turnOn
        case prepare(NewDestination)
        case askForFolders
        case recoverySheet(forSetup: Bool)
        case filesSize(Selection)
        case finishSetup([Int: String], Selection, sizeLimit: Int64?)
        case setSizeLimit(Int64)
        case change(Selection)
        case enterKeysAgain(S3Keys?)
        case openExisting(NewDestination)
        case restore([String], String, URL)
        case setOpensAtLogin(Bool)
        case removeSecondPlace
    }

    private(set) var calls: [Call] = []
    private var damagedSettings: DamagedSettings?
    private var hasDamagedBackup = false
    var state: Result<Situation, Failure> = .success(.notSetUp)
    var access: [FolderAccess] = []
    var configuration: PlaceSettings?
    var restoreResult: Result<RestoreResult, Failure> = .success(.complete)
    var isFailing = false
    var jobProblem: (any Error)?
    /// Whether macOS asks about a folder and nobody answers.
    var isWaitingForAnswer = false
    /// How many bytes the files take up, or nil if that cannot be found out.
    var filesSize: Int64? = 2_500_000_000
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

    func set(missingFolder path: String, in snapshot: String) { missingFolder = (path, snapshot) }
    func set(hasNoDisk: Bool) { self.hasNoDisk = hasNoDisk }
    func set(isRestoringForEver: Bool) { self.isRestoringForEver = isRestoringForEver }
    func set(_ reminder: SheetReminder?) { self.reminder = reminder }
    func set(cannotSaveReminder: Bool) { self.cannotSaveReminder = cannotSaveReminder }
    func set(_ situation: Situation) { state = .success(situation) }
    func failToRead() { state = .failure(Failure()) }
    func set(access: [FolderAccess]) { self.access = access }
    func set(isFailing: Bool) { self.isFailing = isFailing }
    func set(jobProblem: (any Error)?) { self.jobProblem = jobProblem }
    func set(isWaitingForAnswer: Bool) { self.isWaitingForAnswer = isWaitingForAnswer }
    func set(filesSize: Int64?) { self.filesSize = filesSize }
    func set(isMeasuringForEver: Bool) { self.isMeasuringForEver = isMeasuringForEver }
    func set(isWaitingForOwner: Bool) { self.isWaitingForOwner = isWaitingForOwner }
    func damageSettings() { damagedSettings = DamagedSettings() }
    func damageABackup() { hasDamagedBackup = true }
    func set(_ configuration: PlaceSettings) { self.configuration = configuration }
    func set(_ result: Result<RestoreResult, Failure>) { restoreResult = result }

    private func note(_ call: Call) throws {
        calls.append(call)
        if isFailing { throw Failure() }
    }

    func situation() throws -> Situation {
        if let damagedSettings { throw damagedSettings }
        return try state.get()
    }
    func backUpNow() throws { try note(.backUpNow) }
    func stop() throws { try note(.stop) }
    func repairBackgroundJob() throws {
        try note(.repair)
        if let damagedSettings { throw damagedSettings }
        if let jobProblem { throw jobProblem }
    }
    func turnOff() throws { try turn(off: true) }
    func turnOn() throws { try turn(off: false) }
    /// With a `jobProblem`, the choice is saved, but launchd refuses.
    private func turn(off isOff: Bool) throws {
        try note(isOff ? .turnOff : .turnOn)
        configuration?.isTurnedOff = isOff ? true : nil
        if let jobProblem { throw jobProblem }
    }
    func sshKeys(host: String, port: Int) throws -> SSHKeys {
        SSHKeys(ours: "ssh-ed25519 ours", server: try DemoData.hostKey())
    }
    func prepare(_ destination: NewDestination) throws { try note(.prepare(destination)) }
    func askForFolders(_ scope: Selection.Scope) async throws -> [FolderAccess] {
        try note(.askForFolders)
        if isWaitingForAnswer { try await Task.sleep(for: .seconds(600)) }
        return access
    }
    func recoverySheet(forSetup: Bool) async throws -> RecoverySheet {
        try note(.recoverySheet(forSetup: forSetup))
        if isWaitingForOwner { try await Task.sleep(for: .seconds(600)) }
        return RecoverySheet(folder: "/Volumes/Disk/Backup", key: key)
    }
    func filesSize(_ selection: Selection) async throws -> Int64 {
        try note(.filesSize(selection))
        if isMeasuringForEver { try await Task.sleep(for: .seconds(600)) }
        guard let filesSize else { throw Failure() }
        return filesSize
    }
    func sheetReminder() -> SheetReminder? { reminder }
    func save(_ reminder: SheetReminder) throws {
        if cannotSaveReminder { throw Failure() }
        self.reminder = reminder
    }
    func finishSetup(keyGroups: [Int: String], selection: Selection, sizeLimit: Int64?) throws {
        try note(.finishSetup(keyGroups, selection, sizeLimit: sizeLimit))
        try key.confirm(keyGroups)
        if let jobProblem { throw HourlyBackupsOff(reason: "\(jobProblem)", destination: UUID()) }
    }
    func enterKeysAgain(_ key: RecoveryKey, s3Keys: S3Keys?) throws {
        try note(.enterKeysAgain(s3Keys))
    }
    func settings() -> PlaceSettings? { configuration }
    func change(_ selection: Selection) throws {
        try note(.change(selection))
        configuration?.selection = selection
    }
    func setSizeLimit(_ bytes: Int64) throws {
        try note(.setSizeLimit(bytes))
        configuration?.sizeLimit = bytes
    }
    func openExisting(_ place: NewDestination, key: RecoveryKey) throws -> any StoredBackups {
        try note(.openExisting(place))
        guard key == self.key else { throw Failure() }
        return self
    }
    func setOpensAtLogin(_ isOn: Bool) throws {
        try note(.setOpensAtLogin(isOn))
        configuration?.opensAtLogin = isOn
    }
    func removeSecondPlace() throws {
        try note(.removeSecondPlace)
        configuration = nil
        state = .success(.notSetUp)
    }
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
        if isRestoringForEver { try await Task.sleep(for: .seconds(600)) }
        try note(.restore(paths, snapshotID, folder))
        return try restoreResult.get()
    }
}

/// A Mac that notes what it was asked for.
@MainActor
final class TestMac: Mac {
    let home: String
    let reducesMotion = true
    var folder: URL? = URL(filePath: "/Volumes/Disk", directoryHint: .isDirectory)
    /// What happens while the panel is open.
    var onPick: () -> Void = {}
    var doesPrint = true
    var secrets: [String] = []
    var copied: [String] = []
    var notices: [Notice] = []
    var inFinder: [URL] = []
    var isAskedToNotify = false
    var allowsNotifications = true

    init(home: String = DemoData.home) { self.home = home }

    func offer(_ service: FinderService) {}
    func pickFolder(message: String, button: String) -> URL? {
        onPick()
        return folder
    }
    func pickItems(message: String, button: String) -> [URL] { [] }
    func showInFinder(_ urls: [URL]) { inFinder = urls }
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
