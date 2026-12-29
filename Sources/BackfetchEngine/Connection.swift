import BackfetchCore
import Foundation

/// Finds the destination and opens the repository there.
public struct Connection: Sendable {
    /// The folder of the destination, or one just for this connection. ssh finds its files there.
    public var store: JSONStore
    /// See ``SSHSetup/write(for:keyFolder:)``.
    var keyFolder: String?
    /// Where the recovery key and the storage keys are.
    public var secrets: any SecretStore
    /// The restic program.
    public var restic: URL
    /// restic's cache.
    public var cacheDirectory: URL
    /// See ``Repository/shouldStop``. Only for opening the repository.
    var shouldStop: @Sendable () -> String? = { nil }

    /// Creates a value. Nothing is started yet.
    public init(store: JSONStore, secrets: any SecretStore, restic: URL, cacheDirectory: URL) {
        self.store = store
        self.secrets = secrets
        self.restic = restic
        self.cacheDirectory = cacheDirectory
    }

    /// The repository of a finished setup, opened and compared with the one that setup created.
    /// Nil if the backup disk is not connected.
    public func repository(for configuration: Configuration) throws -> Repository? {
        try repository(for: configuration, unlike: nil)
    }

    /// The same, but also nil if neither the place nor the keys have changed since `old`. Then nothing is contacted.
    func repository(
        for configuration: Configuration, unlike old: Repository?
    ) throws -> Repository? {
        guard let key = try secrets.secret(for: SecretName.recoveryKey) else {
            throw MissingSecret.recoveryKey
        }
        guard let runner = try runner(for: configuration.destination, password: key) else {
            return nil
        }
        if let old = old?.restic, old.repository == runner.repository,
            old.password == runner.password, old.environment == runner.environment
        {
            return nil
        }
        let repository = Repository(restic: runner)
        var stoppable = repository
        stoppable.shouldStop = shouldStop
        guard try stoppable.open() == configuration.repositoryID else {
            throw WrongRepository()
        }
        return repository
    }

    /// Prepares restic for a destination, without contacting it. Nil if the backup disk is not
    /// connected.
    public func runner(for destination: Destination, password: String) throws -> ResticRunner? {
        var environment: [String: String] = [:]
        let repository: String
        switch destination {
        case .folder(let folder):
            guard case .here(let path) = try Volumes.locate(folder) else { return nil }
            repository = Destination.Folder.repository(at: path)
        case .sftp(let server):
            try SSHSetup(folder: store.folder).write(for: server, keyFolder: keyFolder)
            repository = server.repository
        case .s3(let bucket):
            // restic would look for other keys on this Mac if one of these were missing.
            guard let id = try secrets.secret(for: SecretName.s3KeyID), !id.isEmpty,
                let secret = try secrets.secret(for: SecretName.s3Secret), !secret.isEmpty
            else { throw MissingSecret.storageLogin }
            environment = ["AWS_ACCESS_KEY_ID": id, "AWS_SECRET_ACCESS_KEY": secret]
            repository = bucket.repository
        }
        var runner = ResticRunner(
            executable: restic, repository: repository, password: password,
            cacheDirectory: cacheDirectory)
        runner.environment = environment
        runner.options = destination.resticArguments
        runner.workingDirectory = store.folder
        return runner
    }
}

/// The names of our secrets in the ``SecretStore``.
public enum SecretName {
    /// The recovery key, which is restic's password.
    public static let recoveryKey = "recovery-key"
    /// The public part of the S3 keys.
    public static let s3KeyID = "s3-access-key-id"
    /// The secret part of the S3 keys.
    public static let s3Secret = "s3-secret-access-key"
}

/// A secret that setup saved is no longer there.
public enum MissingSecret: Error, Equatable, CustomStringConvertible {
    /// The same one for all destinations.
    case recoveryKey
    /// Of a destination with S3 storage.
    case storageLogin

    /// For the user.
    public var description: String {
        switch self {
        case .recoveryKey:
            "Backfetch cannot read the recovery key, because the keychain does not have it. Enter the recovery key "
                + "again in Settings."
        case .storageLogin:
            "Backfetch cannot read the login of the storage provider, because the keychain does not have it. Click "
                + "this location in Settings and enter the login again."
        }
    }
}

/// The destination holds a different backup than the one that was set up.
public struct WrongRepository: Error, CustomStringConvertible {
    /// For the user.
    public var description: String {
        "This is not the backup that was set up on this Mac. If the disk is a copy, connect the "
            + "original."
    }
}
