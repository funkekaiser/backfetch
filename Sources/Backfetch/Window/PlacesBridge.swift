import BackfetchCore
import Foundation

// The windows still know a first and a second place. This shows them the first two destinations of the list as these, so
// that they work until they show the list itself. Everything in this file goes then.

/// The two places that the windows know.
enum Place: CaseIterable, Equatable, Sendable {
    case first
    case second
}

/// What the windows know about one place, with what is shared.
struct PlaceSettings: Equatable, Sendable {
    var destination: Destination
    var selection: Selection?
    var sources: [String] = []
    var exclusions: [Exclusion] = []
    var opensAtLogin: Bool?
    var isTurnedOff: Bool?
    var sizeLimit: Int64?
    /// The name of the disk, for made-up settings.
    var placeName: String?
    private var savedName: String?

    /// What to call the place.
    var shownPlace: String {
        savedName
            ?? SavedDestination(destination: destination, repositoryID: "", diskName: placeName)
            .name
    }

    /// Made-up settings.
    init(destination: Destination, selection: Selection) {
        self.destination = destination
        self.selection = selection
    }

    init(_ settings: BackupSettings, _ saved: SavedDestination) {
        destination = saved.destination
        selection = settings.selection
        sources = settings.sources
        exclusions = settings.exclusions
        opensAtLogin = settings.opensAtLogin
        isTurnedOff = settings.isTurnedOff
        sizeLimit = saved.sizeLimit
        savedName = saved.name
    }
}

/// The part of ``Backend`` and ``DestinationBackend`` that the windows use, for one place.
protocol PlaceBackend: StoredBackups {
    func situation() async throws -> Situation
    func backUpNow() async throws
    func stop() async throws
    func repairBackgroundJob() async throws
    func turnOff() async throws
    func turnOn() async throws
    func sshKeys(host: String, port: Int) async throws -> SSHKeys
    func prepare(_ destination: NewDestination) async throws
    func askForFolders(_ scope: Selection.Scope) async throws -> [FolderAccess]
    func filesSize(_ selection: Selection) async throws -> Int64
    func recoverySheet(forSetup: Bool) async throws -> RecoverySheet
    func sheetReminder() async throws -> SheetReminder?
    func save(_ reminder: SheetReminder) async throws
    func finishSetup(
        keyGroups: [Int: String], selection: Selection, sizeLimit: Int64?
    ) async throws
    func enterKeysAgain(_ key: RecoveryKey, s3Keys: S3Keys?) async throws
    func settings() async throws -> PlaceSettings?
    func change(_ selection: Selection) async throws
    func setSizeLimit(_ bytes: Int64) async throws
    func setOpensAtLogin(_ isOn: Bool) async throws
    func removeSecondPlace() async throws
    func openExisting(
        _ place: NewDestination, key: RecoveryKey
    ) async throws -> any StoredBackups
}

/// A place whose backups are in the list already cannot get others. Add the new destination, then remove the old one.
struct PlaceInUse: Error, CustomStringConvertible {
    var description: String {
        "Backups go here already. Add another destination instead. You can then remove this one."
    }
}

struct BridgedBackend: PlaceBackend {
    let backend: any Backend
    let place: Place

    /// Nil if the list is not that long.
    private func destination() async throws -> (any DestinationBackend)? {
        guard let settings = try await backend.settings() else { return nil }
        let index = place == .first ? 0 : 1
        guard settings.destinations.indices.contains(index) else { return nil }
        return await backend.destination(settings.destinations[index].id)
    }

    private func existing() async throws -> any DestinationBackend {
        guard let destination = try await destination() else { throw UnknownDestination() }
        return destination
    }

    func situation() async throws -> Situation {
        do {
            return try await destination()?.situation() ?? .notSetUp
        } catch let error as DamagedSettings {
            // The first one says it for both.
            if place == .second { return .notSetUp }
            throw error
        }
    }

    func settings() async throws -> PlaceSettings? {
        guard let settings = try await backend.settings(), let id = try await destination()?.id
        else { return nil }
        return settings[id: id].map { PlaceSettings(settings, $0) }
    }

    func repairBackgroundJob() async throws {
        if place == .first { try await backend.repairSharedParts() }
        try await destination()?.repairBackgroundJob()
    }

    func prepare(_ new: NewDestination) async throws {
        if (try? await destination()) != nil { throw PlaceInUse() }
        try await backend.prepare(new)
    }

    func recoverySheet(forSetup: Bool) async throws -> RecoverySheet {
        forSetup
            ? try await backend.newRecoverySheet() : try await existing().recoverySheet()
    }

    func finishSetup(
        keyGroups: [Int: String], selection: Selection, sizeLimit: Int64?
    ) async throws {
        try await backend.finishSetup(
            keyGroups: keyGroups, selection: selection, sizeLimit: sizeLimit)
    }

    func removeSecondPlace() async throws {
        if let id = try await destination()?.id { try await backend.remove(id) }
    }

    func backUpNow() async throws { try await existing().backUpNow() }
    func stop() async throws { try await existing().stop() }
    func setSizeLimit(_ bytes: Int64) async throws { try await existing().setSizeLimit(bytes) }
    func enterKeysAgain(_ key: RecoveryKey, s3Keys: S3Keys?) async throws {
        try await existing().enterKeysAgain(key, s3Keys: s3Keys)
    }

    func turnOff() async throws { try await backend.turnOff() }
    func turnOn() async throws { try await backend.turnOn() }
    func change(_ selection: Selection) async throws { try await backend.change(selection) }
    func setOpensAtLogin(_ isOn: Bool) async throws { try await backend.setOpensAtLogin(isOn) }
    func sheetReminder() async throws -> SheetReminder? { try await backend.sheetReminder() }
    func save(_ reminder: SheetReminder) async throws { try await backend.save(reminder) }
    func sshKeys(host: String, port: Int) async throws -> SSHKeys {
        try await backend.sshKeys(host: host, port: port)
    }
    func askForFolders(_ scope: Selection.Scope) async throws -> [FolderAccess] {
        try await backend.askForFolders(scope)
    }
    func filesSize(_ selection: Selection) async throws -> Int64 {
        try await backend.filesSize(selection)
    }
    func openExisting(
        _ place: NewDestination, key: RecoveryKey
    ) async throws -> any StoredBackups { try await backend.openExisting(place, key: key) }

    func snapshots() async throws -> [Snapshot] { try await existing().snapshots() }
    func files(in snapshotID: String, folder: String) async throws -> [BackedUpItem] {
        try await existing().files(in: snapshotID, folder: folder)
    }
    func versions(
        of path: String, in snapshots: [Snapshot],
        onProgress: @escaping @Sendable (SearchProgress) -> Void
    ) async throws -> FileVersions {
        try await existing().versions(of: path, in: snapshots, onProgress: onProgress)
    }
    func restore(
        _ paths: [String], from snapshotID: String, into folder: URL,
        onProgress: @escaping @Sendable (RestoreProgress) -> Void
    ) async throws -> RestoreResult {
        try await existing().restore(
            paths, from: snapshotID, into: folder, onProgress: onProgress)
    }
}
