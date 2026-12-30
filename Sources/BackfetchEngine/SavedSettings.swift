import BackfetchCore
import Foundation
import Synchronization

/// The file with the settings, and the folders of the destinations. The list in the file alone decides which
/// destinations there are.
///
/// A folder has the status, the lock and the small files of one destination. It is only made after the destination is in
/// the list, and removed after it is off it. So a folder without settings means that these are lost.
struct SavedSettings: Sendable {
    /// Only one change of the settings or the background jobs at a time. Otherwise two changes could undo each other,
    /// and two setups could choose the same disk.
    static let changing = Mutex(())
    /// Where the SSH key is, seen from the folder of a destination. All have the same.
    static let keyFolder = "../.."

    /// Our own folder.
    let root: JSONStore

    /// The settings, if setup was finished on this Mac and in this account. Throws ``DamagedSettings``.
    ///
    /// Never use those of another Mac, or of another account: restic would remove the lock of a backup that runs there,
    /// and `prune` would then delete what it has just saved.
    func current() throws -> BackupSettings? {
        guard let settings = try saved(), try settings.host == ThisMac.id() else { return nil }
        return settings
    }

    /// The same, also if they were copied from another Mac.
    func saved() throws -> BackupSettings? {
        do {
            if let settings = try root.read(BackupSettings.self, from: FileName.config) {
                return settings
            }
        } catch is UnreadableFile {
            throw DamagedSettings()
        }
        // Lost, and not "never set up".
        guard try folders().isEmpty else { throw DamagedSettings() }
        return nil
    }

    /// The settings and an entry in the list. Throws if it is not there.
    func listed(_ id: UUID) throws -> (BackupSettings, SavedDestination) {
        guard let settings = try current() else { throw NotSetUp() }
        guard let destination = settings[id: id] else { throw UnknownDestination() }
        return (settings, destination)
    }

    /// Changes only what `change` changes, in the settings as they are now.
    func change(_ change: (inout BackupSettings) throws -> Void) throws {
        try Self.changing.withLock { _ in
            guard var settings = try current() else { throw NotSetUp() }
            try change(&settings)
            try save(settings)
        }
    }

    func save(_ settings: BackupSettings) throws {
        try root.write(settings, to: FileName.config)
    }

    // MARK: - Folders

    private var allFolders: URL { root.folder.appending(path: "destinations") }

    private func folder(of id: UUID) -> URL { allFolders.appending(path: id.uuidString) }

    /// The folder of a destination, which may not be there yet. Then every file is missing.
    func store(of id: UUID) -> JSONStore { JSONStore(unchecked: folder(of: id)) }

    /// The same, and creates it if needed. Only for a destination in the list.
    func createStore(of id: UUID) throws -> JSONStore {
        _ = try JSONStore(folder: allFolders)
        return try JSONStore(folder: folder(of: id))
    }

    /// The destinations that have a folder, whether they are in the list or not.
    func folders() throws -> [UUID] {
        do {
            return try FileManager.default.contentsOfDirectory(atPath: allFolders.path)
                .compactMap(UUID.init(uuidString:))
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
    }

    /// For a destination that is not in the list any more.
    func removeFolder(of id: UUID) throws {
        try FileManager.default.removeItem(at: folder(of: id))
    }
}

extension SecretStore {
    /// The secrets for one destination, if this has those of all: the recovery key, which all share, and a login of its
    /// own.
    func entries(of id: UUID) -> any SecretStore { SecretsOfDestination(all: self, id: id) }
}

private struct SecretsOfDestination: SecretStore {
    var all: any SecretStore
    var id: UUID

    private func name(_ account: String) -> String {
        account == SecretName.recoveryKey ? account : "\(account)-\(id.uuidString)"
    }
    func secret(for account: String) throws -> String? { try all.secret(for: name(account)) }
    func add(_ secret: String, for account: String) throws {
        try all.add(secret, for: name(account))
    }
    func remove(_ account: String) throws { try all.remove(name(account)) }
}

extension SavedSettings {
    /// To a destination in the list.
    ///
    /// - Parameter secrets: those of all destinations.
    func connection(
        to id: UUID, secrets: any SecretStore, restic: URL, cacheDirectory: URL
    ) throws -> Connection {
        var connection = Connection(
            store: try createStore(of: id), secrets: secrets.entries(of: id), restic: restic,
            cacheDirectory: cacheDirectory)
        connection.keyFolder = Self.keyFolder
        return connection
    }
}
