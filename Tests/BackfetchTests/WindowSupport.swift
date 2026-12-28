import BackfetchCore
import Foundation

@testable import Backfetch

/// A backend that notes the calls and does what the test says.
actor TestBackend: Backend {
    struct Failure: Error, CustomStringConvertible {
        var description = "It did not work."
    }

    enum Call: Equatable {
        case backUpNow
        case stop
        case repair
        case prepare
        case askForFolders
        case recoverySheet
        case finishSetup([Int: String], Selection)
        case change(Selection)
        case enterKeysAgain(S3Keys?)
        case openExisting(NewDestination)
        case restore([String], String, URL)
    }

    private(set) var calls: [Call] = []
    var state: Result<Situation, Failure> = .success(.notSetUp)
    var access: [FolderAccess] = []
    var configuration: Configuration?
    var restoreResult: Result<RestoreResult, Failure> = .success(.complete)
    var isFailing = false
    let key = RecoveryKey.random()

    func set(_ situation: Situation) { state = .success(situation) }
    func failToRead() { state = .failure(Failure()) }
    func set(access: [FolderAccess]) { self.access = access }
    func set(isFailing: Bool) { self.isFailing = isFailing }
    func set(_ configuration: Configuration) { self.configuration = configuration }
    func set(_ result: Result<RestoreResult, Failure>) { restoreResult = result }

    private func note(_ call: Call) throws {
        calls.append(call)
        if isFailing { throw Failure() }
    }

    func situation() throws -> Situation { try state.get() }
    func backUpNow() throws { try note(.backUpNow) }
    func stop() throws { try note(.stop) }
    func repairBackgroundJob() throws { try note(.repair) }
    func sshKeys(host: String, port: Int) throws -> SSHKeys {
        SSHKeys(ours: "ssh-ed25519 ours", server: try DemoData.hostKey())
    }
    func prepare(_ destination: NewDestination) throws { try note(.prepare) }
    func askForFolders(_ scope: Selection.Scope) throws -> [FolderAccess] {
        try note(.askForFolders)
        return access
    }
    func recoverySheet() throws -> RecoverySheet {
        try note(.recoverySheet)
        return RecoverySheet(repository: "local:/Volumes/Disk/Backup", region: nil, key: key)
    }
    func finishSetup(keyGroups: [Int: String], selection: Selection) throws {
        try note(.finishSetup(keyGroups, selection))
        try key.confirm(keyGroups)
    }
    func enterKeysAgain(_ key: RecoveryKey, s3Keys: S3Keys?) throws {
        try note(.enterKeysAgain(s3Keys))
    }
    func settings() -> Configuration? { configuration }
    func change(_ selection: Selection) throws {
        try note(.change(selection))
        configuration?.selection = selection
    }
    func openExisting(_ place: NewDestination, key: RecoveryKey) throws -> any StoredBackups {
        try note(.openExisting(place))
        return self
    }
    func snapshots() -> [Snapshot] { DemoData.snapshots(now: Date()) }
    func files(in snapshotID: String, folder: String) -> [BackedUpItem] {
        DemoData.files(in: folder, now: Date())
    }
    func versions(of path: String) -> [FileVersion] { [] }
    func restore(
        _ paths: [String], from snapshotID: String, into folder: URL,
        onProgress: @escaping @Sendable (RestoreProgress) -> Void
    ) throws -> RestoreResult {
        try note(.restore(paths, snapshotID, folder))
        return try restoreResult.get()
    }
}

/// A Mac that notes what it was asked for.
@MainActor
final class TestMac: Mac {
    let home = DemoData.home
    let reducesMotion = true
    var opensAtLogin = false
    var folder: URL? = URL(filePath: "/Volumes/Disk/Backup", directoryHint: .isDirectory)
    var doesPrint = true
    var secrets: [String] = []
    var notices: [Notice] = []
    var isAskedToNotify = false
    var allowsNotifications = true

    func pickFolder(message: String, button: String) -> URL? { folder }
    func pickItems(message: String, button: String) -> [URL] { [] }
    func showInFinder(_ url: URL) {}
    func openFullDiskAccess() {}
    func openNotificationSettings() {}
    func print(_ sheet: RecoverySheet) -> Bool { doesPrint }
    func copy(_ text: String, isSecret: Bool) { if isSecret { secrets.append(text) } }
    func setOpensAtLogin(_ isOn: Bool) { opensAtLogin = isOn }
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
