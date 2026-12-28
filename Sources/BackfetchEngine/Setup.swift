import BackfetchCore
import Darwin
import Foundation
import Synchronization

/// Sets Backfetch up, and has the keys typed in again. The public functions are those of ``Backend``, which says
/// what they promise.
///
/// Until ``finishSetup(keyGroups:selection:sizeLimit:)``, only the keychain remembers anything. So a setup that was broken
/// off begins again with the destination, and finds its empty repository by the key that opens it.
public final class Setup: Sendable {
    private let store: JSONStore
    private let secrets: any SecretStore
    private let restic: URL
    private let cacheDirectory: URL
    private let home: String
    private let questions: FolderQuestions
    private let confirmOwner: @Sendable () async throws -> Void
    /// Throws if the folder is on the disk of the home folder.
    private let refuseDiskOfHome: @Sendable (URL) throws -> Void
    /// How many seconds creating a repository may take in all. restic itself tries for up to 15 minutes.
    private let limit: TimeInterval

    /// What `prepare` has got ready for the next steps.
    private struct Prepared {
        var destination: Destination
        var repositoryID: String
        /// The keys for its storage. Not saved yet, because the backups may still need those of the old place.
        var secrets: [String: String]
    }
    private let prepared = Mutex<Prepared?>(nil)
    /// Held by whoever reads the settings to change them, or two changes at once could undo each other.
    private let changingSettings = Mutex(())

    /// Creates a value. Nothing is started yet.
    ///
    /// - Parameters:
    ///   - store: our folder, the same as for ``BackupJob``.
    ///   - secrets: where the keys are saved.
    ///   - restic: the restic program.
    ///   - cacheDirectory: restic's cache.
    ///   - home: the full path of the home folder.
    ///   - questions: only tests have their own.
    ///   - confirmOwner: returns if the user may see the key, see ``OwnerCheck``. Never left out, or a test could
    ///     ask a real question.
    init(
        store: JSONStore, secrets: any SecretStore, restic: URL, cacheDirectory: URL, home: String,
        questions: FolderQuestions? = nil, limit: TimeInterval = 120,
        refuseDiskOfHome: (@Sendable (URL) throws -> Void)? = nil,
        confirmOwner: @escaping @Sendable () async throws -> Void
    ) {
        self.store = store
        self.secrets = secrets
        self.restic = restic
        self.cacheDirectory = cacheDirectory
        self.home = home
        self.questions = questions ?? FolderQuestions(home: home)
        self.limit = limit
        self.confirmOwner = confirmOwner
        self.refuseDiskOfHome =
            refuseDiskOfHome ?? { try Volumes.refuseDisk(ofHome: URL(filePath: home), for: $0) }
    }

    // MARK: - The steps

    /// See ``Backend/sshKeys(host:port:)``.
    public func sshKeys(host: String, port: Int) async throws -> SSHKeys {
        try await onOwnThread { [store] _ in
            // First the server, because its address is what can be wrong.
            let server = try SSHSetup.scanHostKey(host: host, port: port)
            return SSHKeys(ours: try SSHSetup(folder: store.folder).publicKey(), server: server)
        }
    }

    /// See ``Backend/prepare(_:)``.
    public func prepare(_ destination: NewDestination) async throws {
        try await onOwnThread { try self.prepare(destination, shouldStop: $0) }
    }

    /// See ``Backend/askForFolders(_:)``.
    public func askForFolders(_ scope: Selection.Scope) async throws -> [FolderAccess] {
        try await onOwnThread { [questions] in try questions.ask(scope, shouldStop: $0) }
    }

    /// See ``Backend/filesSize(_:)``.
    public func filesSize(_ selection: Selection) async throws -> Int64 {
        try await onOwnThread { [home, questions] shouldStop in
            let names = try Library.names(
                home: home, system: questions.system, limit: questions.limit,
                shouldStop: shouldStop)
            let (sources, exclusions) = try selection.sourcesAndExclusions(
                home: home, library: names)
            return try ICloudScan(
                sources: sources, exclusions: exclusions, system: questions.system,
                limit: questions.limit, shouldStop: shouldStop
            ).size
        }
    }

    /// See ``Backend/recoverySheet(forSetup:)``.
    public func recoverySheet(forSetup: Bool) async throws -> RecoverySheet {
        let settings = try usableSettings()
        let prepared = prepared.withLock { $0?.destination }
        guard let destination = forSetup ? prepared : settings?.destination else {
            throw SetupProblem.noDestination
        }
        if settings != nil { try await confirmOwner() }
        return try await onOwnThread { _ in
            let key = try self.savedKey()
            switch destination {
            case .folder(let folder):
                guard case .here(let path) = try Volumes.locate(folder) else {
                    throw DestinationNotConnected()
                }
                return RecoverySheet(folder: path, key: key)
            case .sftp(let server): return RecoverySheet(server: server, key: key)
            case .s3(let storage): return RecoverySheet(storage: storage, key: key)
            }
        }
    }

    /// Checks the three groups and saves the settings. Does not turn on the hourly backups.
    /// See ``Backend/finishSetup(keyGroups:selection:sizeLimit:)``.
    public func finishSetup(
        keyGroups: [Int: String], selection: Selection, sizeLimit: Int64?
    ) async throws {
        try await onOwnThread { _ in
            guard let prepared = self.prepared.withLock({ $0 }) else {
                throw SetupProblem.noDestination
            }
            // Read again, because the backups will need this one, and not the one in our memory.
            let key = try self.savedKey()
            try key.confirm(keyGroups)
            var settings = Configuration(
                destination: prepared.destination, repositoryID: prepared.repositoryID,
                host: try ThisMac.id(), selection: selection)
            // Something that every backup would refuse has to come out now.
            try settings.applyingSelection(home: self.home, library: []).validate()
            // The saved key can be another one by now, if it was typed in again in the settings meanwhile.
            let secrets = prepared.secrets.merging([SecretName.recoveryKey: key.text]) { $1 }
            guard
                try self.connection(to: prepared.destination, secrets).repository(for: settings)
                    != nil
            else { throw DestinationNotConnected() }

            try self.changingSettings.withLock { _ in
                try BackupLock.run(in: self.store) {
                    do {
                        if var old = try self.finishedSettings() {
                            // Only the place changes.
                            old.destination = settings.destination
                            old.repositoryID = settings.repositoryID
                            settings = old
                        }
                    } catch is DamagedSettings {
                        try self.store.putAside(FileName.config, now: .now)
                    }
                    // It belongs to the place, so one from before does not count.
                    settings.sizeLimit = settings.destination.isDisk ? nil : sizeLimit
                    try self.replaceSecrets(with: prepared.secrets)
                    // One from another Mac or an earlier setup would say that there are backups. Removed first, so
                    // that the new settings never go with it.
                    try self.store.remove(FileName.status)
                    try self.store.write(settings, to: FileName.config)
                }
            }
            self.prepared.withLock { $0 = nil }
        }
    }

    /// See ``Backend/enterKeysAgain(_:s3Keys:)``.
    public func enterKeysAgain(_ key: RecoveryKey, s3Keys: S3Keys?) async throws {
        try await onOwnThread { shouldStop in
            guard let settings = try self.finishedSettings() else { throw NotSetUp() }
            var typed = [SecretName.recoveryKey: key.text]
            if case .s3 = settings.destination {
                typed.merge(try Self.secrets(s3Keys)) { $1 }
            }
            var connection = self.connection(TypedSecrets(values: typed))
            connection.shouldStop = shouldStop
            guard try connection.repository(for: settings) != nil else {
                throw DestinationNotConnected()
            }
            try self.replaceSecrets(with: typed)
        }
    }

    // MARK: - Backups that exist already

    /// See ``Backend/openExisting(_:key:)``.
    public func openExisting(
        _ place: NewDestination, key: RecoveryKey
    ) async throws -> any StoredBackups {
        try await onOwnThread { shouldStop in
            var (destination, secrets) = try self.checked(
                place, isForNewBackups: false, shouldStop: shouldStop)
            secrets[SecretName.recoveryKey] = key.text
            let connection = try self.connection(to: destination, secrets)
            guard let runner = try connection.runner(for: destination, password: key.text) else {
                throw DestinationNotConnected()
            }
            var repository = Repository(restic: runner)
            repository.shouldStop = shouldStop
            let id: String
            do {
                id = try repository.open()
            } catch RepositoryError.restic(.noRepository, _) {
                throw SetupProblem.noBackup
            }
            // Only in memory, and only to find the same repository again.
            let settings = Configuration(
                destination: destination, repositoryID: id, host: "", selection: Selection())
            return OpenedBackups(connection: connection, mayLock: false) { settings }
        }
    }

    /// To a place that is not in the settings, or not yet.
    private func connection(
        to destination: Destination, _ secrets: [String: String]
    ) throws -> Connection {
        var connection = connection(TypedSecrets(values: secrets))
        if case .sftp = destination { connection.store = try storeForOtherServer() }
        return connection
    }

    /// A folder with our SSH key where ssh finds the host key of the other server. The backups of this Mac read
    /// theirs from our own folder, maybe at the same time.
    private func storeForOtherServer() throws -> JSONStore {
        let other = try JSONStore(folder: store.folder.appending(path: "other-server"))
        let link = other.folder.appending(path: Destination.SFTP.keyFile).path
        guard symlink("../\(Destination.SFTP.keyFile)", link) == 0 || errno == EEXIST else {
            throw POSIXFailure("symlink")
        }
        return other
    }

    // MARK: - Creating the repository

    private func prepare(
        _ new: NewDestination, shouldStop: @escaping @Sendable () -> String?
    ) throws {
        // If this fails, the setup must not go on with an earlier destination.
        prepared.withLock { $0 = nil }

        let (destination, s3Secrets) = try checked(
            new, isForNewBackups: true, shouldStop: shouldStop)

        // The key is saved before the repository exists. The other way round, a setup that was broken off could
        // leave a repository that nobody can open.
        let key = try savedOrNewKey()
        let connection = try connection(to: destination, s3Secrets)
        guard let runner = try connection.runner(for: destination, password: key.text) else {
            throw DestinationNotConnected()
        }
        let repositoryID = try create(Repository(restic: runner), shouldStop: shouldStop)
        prepared.withLock {
            $0 = Prepared(
                destination: destination, repositoryID: repositoryID, secrets: s3Secrets)
        }
    }

    /// The destination and the keys for its storage, if it needs some.
    private func checked(
        _ new: NewDestination, isForNewBackups: Bool, shouldStop: () -> String?
    ) throws -> (Destination, secrets: [String: String]) {
        switch new {
        case .folder(let folder) where isForNewBackups:
            (.folder(try checkedOrNew(folder, shouldStop: shouldStop)), [:])
        case .folder(let folder):
            (
                .folder(try checked(folder, isForNewBackups: false, shouldStop: shouldStop)),
                [:]
            )
        case .sftp(let server): (.sftp(server), [:])
        case .s3(let bucket, let keys): (.s3(bucket), try Self.secrets(keys))
        }
    }

    /// Creates the folder if it is not there, and removes it again if it is refused.
    private func checkedOrNew(
        _ folder: URL, shouldStop: () -> String?
    ) throws -> Destination.Folder {
        // First, because opening it can make macOS ask, and a disk can hang.
        try FolderCheck.run(
            [folder.deletingLastPathComponent().path], system: questions.system,
            limit: questions.limit, shouldStop: shouldStop)
        let isNew = mkdir(folder.path, 0o700) == 0
        if !isNew, errno != EEXIST {
            let failure = POSIXFailure("mkdir")
            throw failure.code == ENOENT ? SetupProblem.diskIsGone : SetupProblem.noAccess(failure)
        }
        do {
            return try checked(folder, isForNewBackups: true, shouldStop: shouldStop)
        } catch {
            // Only removes an empty folder.
            if isNew { rmdir(folder.path) }
            throw error
        }
    }

    /// Refuses a folder that could not be used, or that no backup would find again.
    private func checked(
        _ folder: URL, isForNewBackups: Bool, shouldStop: () -> String?
    ) throws -> Destination.Folder {
        try FolderCheck.run(
            [folder.path], system: questions.system, limit: questions.limit, shouldStop: shouldStop)
        do {
            guard try !Self.isLeftOverMountPoint(folder) else {
                throw SetupProblem.diskIsGone
            }
            let destination = try Volumes.destination(
                for: folder, isForNewBackups: isForNewBackups)
            guard isForNewBackups else { return destination }
            guard access(folder.path, W_OK) == 0 else { throw SetupProblem.notWritable }
            try refuseDiskOfHome(folder)
            try Volumes.refuseFolder(inHome: URL(filePath: home), for: folder)
            return destination
        } catch let failure as POSIXFailure {
            throw SetupProblem.noAccess(failure)
        }
    }

    /// Whether this is an ordinary folder on the startup disk where another disk used to be. A backup there would
    /// fill the startup disk.
    ///
    /// - Parameter mounts: where macOS shows other disks.
    static func isLeftOverMountPoint(_ folder: URL, mounts: String = "/Volumes") throws -> Bool {
        let path = try Volumes.realPath(of: folder)
        return try path.hasPrefix(Volumes.realPath(of: URL(filePath: mounts)) + "/")
            && Volumes.areOnSameVolume(path, mounts)
    }

    /// Creates the repository, or takes the empty one of a setup that was broken off. Any other stays untouched.
    private func create(
        _ repository: Repository, shouldStop: @escaping @Sendable () -> String?
    ) throws -> String {
        let start = SuspendingClock.now
        let noAnswer = "no answer"
        var repository = repository
        repository.shouldStop = { [limit] in
            shouldStop() ?? (start.duration(to: .now) >= .seconds(limit) ? noAnswer : nil)
        }
        do {
            do {
                return try repository.create()
            } catch RepositoryError.alreadyExists {
                return try emptyRepository(repository)
            }
        } catch RepositoryError.restic(.stopped, reason: noAnswer) {
            throw RepositoryError.noAnswer(reason: nil)
        } catch RepositoryError.restic(.other, let reason?)
            where reason.contains("already contains keys")
        {
            // Either `init` was killed halfway, or somebody's backup is damaged. Nobody can tell, so it stays.
            throw SetupProblem.unfinishedRepository
        }
    }

    /// The ID of the repository that is there already, if it is ours and nothing was saved in it yet.
    private func emptyRepository(_ repository: Repository) throws -> String {
        let id: String
        do {
            id = try repository.open()
        } catch RepositoryError.restic(.wrongPassword, _) {
            throw RepositoryError.alreadyExists
        }
        // Settings and key can have come along from another Mac, which still uses its repository.
        let isCopied: Bool
        do {
            isCopied = try store.read(Configuration.self, from: FileName.config)?.repositoryID == id
        } catch is UnreadableFile {
            // Otherwise a second try of a new setup would refuse the repository of the first.
            isCopied = false
        }
        guard !isCopied, try repository.snapshots().isEmpty else {
            throw RepositoryError.alreadyExists
        }
        return id
    }

    // MARK: - Settings and keys

    /// The settings, if setup was finished on this Mac and in this account. Throws ``DamagedSettings``.
    func finishedSettings() throws -> Configuration? {
        let settings: Configuration?
        do {
            settings = try store.read(Configuration.self, from: FileName.config)
        } catch is UnreadableFile {
            throw DamagedSettings()
        }
        return try settings?.host == ThisMac.id() ? settings : nil
    }

    /// Changes only what `change` changes, in the settings as they are now.
    func changeSettings(
        _ change: @escaping @Sendable (inout Configuration) throws -> Void
    ) async throws {
        try await onOwnThread { _ in
            try self.changingSettings.withLock { _ in
                guard var settings = try self.finishedSettings() else { throw NotSetUp() }
                try change(&settings)
                try self.store.write(settings, to: FileName.config)
            }
        }
    }

    /// For the steps of a new setup, which is the way out if the settings are damaged.
    private func usableSettings() throws -> Configuration? {
        do { return try finishedSettings() } catch is DamagedSettings { return nil }
    }

    private func connection(_ secrets: TypedSecrets) -> Connection {
        Connection(store: store, secrets: secrets, restic: restic, cacheDirectory: cacheDirectory)
    }

    private func savedKey() throws -> RecoveryKey {
        guard let text = try secrets.secret(for: SecretName.recoveryKey) else {
            throw MissingSecret(name: "recovery key")
        }
        return try RecoveryKey(typed: text)
    }

    /// Never replaces a key, not even one that cannot be read: there may be a backup that needs it.
    private func savedOrNewKey() throws -> RecoveryKey {
        do {
            return try savedKey()
        } catch is MissingSecret {
            let key = RecoveryKey.random()
            try secrets.add(key.text, for: SecretName.recoveryKey)
            return key
        } catch let failure as KeychainFailure {
            throw SetupProblem.unreadableKey(failure)
        }
    }

    private static func secrets(_ keys: S3Keys?) throws -> [String: String] {
        guard let keys, !keys.id.isEmpty, !keys.secret.isEmpty else {
            throw SetupProblem("Enter both keys from your storage provider.")
        }
        return [SecretName.s3KeyID: keys.id, SecretName.s3Secret: keys.secret]
    }

    /// Only for secrets that have just opened the repository. Removing works even if macOS no longer lets us read
    /// the old one.
    private func replaceSecrets(with new: [String: String]) throws {
        for (name, secret) in new {
            try secrets.remove(name)
            try secrets.add(secret, for: name)
        }
    }
}

/// What the user has typed in, to try it before it is saved.
private struct TypedSecrets: SecretStore {
    var values: [String: String]

    func secret(for account: String) throws -> String? { values[account] }
    func add(_ secret: String, for account: String) throws { throw SecretExists(account: account) }
    func remove(_ account: String) throws { throw SecretExists(account: account) }
}

/// Why setup cannot go on, with an explanation for the user.
public struct SetupProblem: Error, Equatable, CustomStringConvertible {
    /// What is wrong and what to do about it.
    public let description: String

    init(_ description: String) { self.description = description }

    static let noDestination = SetupProblem("First choose where the backups go.")
    static let diskIsGone = SetupProblem(
        "This disk is no longer connected. Connect it and choose the folder again.")
    static let notWritable = SetupProblem(
        "Nothing can be saved in this folder. Choose one that you are allowed to change.")
    static let unfinishedRepository = SetupProblem(
        "This place contains a part of a backup that cannot be used. It was not changed. Choose another, "
            + "empty folder.")

    static let noBackup = SetupProblem(
        "There is no backup in this place. Compare it with your recovery sheet. On a disk, choose the "
            + "backup folder itself, which contains a file named “config”.")

    static let diskNeedsNoLimit = SetupProblem(
        "Your backups go to a disk now. It needs no size limit, because the disk itself is the limit."
    )

    static func noAccess(_ failure: POSIXFailure) -> SetupProblem {
        SetupProblem(
            "Backfetch cannot use this folder: \(String(cString: strerror(failure.code))). Choose another "
                + "one, or allow access in System Settings under Privacy & Security.")
    }

    static func unreadableKey(_ failure: KeychainFailure) -> SetupProblem {
        SetupProblem(
            "There is a recovery key from an earlier setup, but Backfetch cannot read it "
                + "(\(failure.status)). Unlock the login keychain and try again. If that does not help, open "
                + "the app Keychain Access, delete the entry “Backfetch” with the account "
                + "“\(SecretName.recoveryKey)”, and set up Backfetch again. Backups made with the old key can "
                + "then only be opened with its recovery sheet.")
    }
}
