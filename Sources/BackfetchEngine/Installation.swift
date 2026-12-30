import BackfetchCore
import Foundation

/// What everything that works with the backups needs: our folder, the secrets, restic and the home folder.
public struct Installation: Sendable {
    /// Our own folder, with the settings.
    public var root: JSONStore
    /// Where the recovery key and the logins of all destinations are.
    public var secrets: any SecretStore
    /// The restic program.
    public var restic: URL
    /// restic's cache.
    public var cacheDirectory: URL
    /// The full path of the home folder.
    public var home: String

    /// Creates a value. Nothing is started yet.
    public init(
        root: JSONStore, secrets: any SecretStore, restic: URL, cacheDirectory: URL, home: String
    ) {
        self.root = root
        self.secrets = secrets
        self.restic = restic
        self.cacheDirectory = cacheDirectory
        self.home = home
    }

    var saved: SavedSettings { SavedSettings(root: root) }

    /// To a destination in the list.
    func connection(to id: UUID) throws -> Connection {
        var connection = Connection(
            store: try saved.createStore(of: id), secrets: secrets.entries(of: id), restic: restic,
            cacheDirectory: cacheDirectory)
        connection.keyFolder = SavedSettings.keyFolder
        return connection
    }
}
