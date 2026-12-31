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
    /// Of the app and of macOS, for the log.
    public let versions: LogEvent.Versions

    /// Creates a value. Nothing is started yet.
    ///
    /// - Parameter version: of the app, or nil for a development version.
    public init(
        root: JSONStore, secrets: any SecretStore, restic: URL, cacheDirectory: URL, home: String,
        version: String? = nil
    ) {
        self.root = root
        self.secrets = secrets
        self.restic = restic
        self.cacheDirectory = cacheDirectory
        self.home = home
        versions = .init(app: version, system: ProcessInfo.processInfo.operatingSystemVersion)
    }

    /// What has happened, for the user and whoever helps them.
    public var log: LogFile { LogFile(folder: root.folder) }

    var saved: SavedSettings { SavedSettings(root: root) }

    /// To a destination in the list.
    func connection(to id: UUID) throws -> Connection {
        let isSecond = try saved.listed(id).1.hasLoginInSecondPlace == true
        var connection = Connection(
            store: try saved.createStore(of: id),
            secrets: secrets.entries(of: id, isSecond: isSecond), restic: restic,
            cacheDirectory: cacheDirectory)
        connection.keyFolder = SavedSettings.keyFolder
        return connection
    }
}
