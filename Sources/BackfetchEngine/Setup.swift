import BackfetchCore
import Darwin
import Foundation
import Synchronization

/// Sets up one place for the backups, and has the keys typed in again. The public functions are those of
/// ``Backend``, which says what they promise.
///
/// Until ``finishSetup(keyGroups:selection:sizeLimit:)``, only the keychain remembers anything. So a setup that was broken
/// off begins again with the destination, and finds its empty repository by the key that opens it.
public final class Setup: Sendable {
    private let place: Place
    private let saved: SavedSettings
    /// The folder of the place.
    private let store: JSONStore
    private let secrets: any SecretStore
    /// Those of the other place, which has the same recovery key.
    private let otherSecrets: any SecretStore
    private let restic: URL
    private let cacheDirectory: URL
    private let home: String
    private let questions: FolderQuestions
    private let confirmOwner: @Sendable () async throws -> Void
    /// Throws if the folder is on the disk of the home folder or of the other place.
    private let refuseDiskInUse: @Sendable (URL) throws -> Void
    /// How many seconds creating a repository may take in all. restic itself tries for up to 15 minutes.
    private let limit: TimeInterval

    /// What `prepare` has got ready for the next steps.
    private struct Prepared {
        var destination: Destination
        var repositoryID: String
        /// See ``Configuration/placeName``.
        var name: String?
        /// The keys for its storage. Not saved yet, because the backups may still need those of the old place.
        var secrets: [String: String]
    }
    private let prepared = Mutex<Prepared?>(nil)
    /// The key that was made in this setup, until setup is finished. Only this one may anybody see.
    private let newKey = Mutex<RecoveryKey?>(nil)

    /// Creates a value. Nothing is started yet.
    ///
    /// - Parameters:
    ///   - place: which one to set up. The second one only after the first.
    ///   - store: our own folder, whatever the place.
    ///   - secrets: where the keys of both places are saved.
    ///   - restic: the restic program.
    ///   - cacheDirectory: restic's cache.
    ///   - home: the full path of the home folder.
    ///   - questions: only tests have their own.
    ///   - confirmOwner: returns if the user may see the key, see ``OwnerCheck``. Never left out, or a test could
    ///     ask a real question.
    init(
        place: Place = .first, store: JSONStore, secrets: any SecretStore, restic: URL,
        cacheDirectory: URL, home: String,
        questions: FolderQuestions? = nil, limit: TimeInterval = 120,
        refuseDiskInUse: (@Sendable (URL) throws -> Void)? = nil,
        confirmOwner: @escaping @Sendable () async throws -> Void
    ) {
        let saved = SavedSettings(store: store, place: .first).of(place)
        self.place = place
        self.saved = saved
        self.store = saved.store
        self.secrets = secrets.entries(of: place)
        otherSecrets = secrets.entries(of: place.other)
        self.restic = restic
        self.cacheDirectory = cacheDirectory
        self.home = home
        self.questions = questions ?? FolderQuestions(home: home)
        self.limit = limit
        self.confirmOwner = confirmOwner
        self.refuseDiskInUse =
            refuseDiskInUse ?? {
                try Volumes.refuseDisk(ofHome: URL(filePath: home), for: $0)
                // Unreadable settings do not say where the backups are, and those from another Mac do not matter.
                if case .folder(let other) = (try? saved.other.own())?.destination {
                    try Volumes.refuseDisk(ofOtherPlace: other, for: $0)
                }
            }
    }

    // MARK: - The steps

    /// See ``Backend/sshKeys(host:port:)``.
    public func sshKeys(host: String, port: Int) async throws -> SSHKeys {
        try await onOwnThread { [store] _ in
            try self.createFolder()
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
        let key = try await onOwnThread { _ in try self.savedKey() }
        if !forSetup {
            try await onOwnThread {
                try self.refuseWrongKey(key, for: destination, shouldStop: $0)
            }
        }
        // Not only if there are settings: they can be damaged or deleted, and backups have this key all the same.
        // The saved key can be an old one again, if it was entered in the settings meanwhile.
        if !forSetup || newKey.withLock({ $0 }) != key { try await confirmOwner() }
        return try await onOwnThread { _ in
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

    /// Setup of a new place makes another key if the saved one is lost, and it may never be finished. A sheet with
    /// that key would not open the backups in the settings.
    ///
    /// Any other problem, such as no connection, is no reason to keep the key from its owner.
    private func refuseWrongKey(
        _ key: RecoveryKey, for destination: Destination,
        shouldStop: @escaping @Sendable () -> String?
    ) throws {
        let connection = Connection(
            store: store, secrets: secrets, restic: restic, cacheDirectory: cacheDirectory)
        do {
            guard let runner = try connection.runner(for: destination, password: key.text) else {
                return
            }
            var repository = Repository(restic: runner)
            repository.shouldStop = shouldStop
            try repository.open()
        } catch RepositoryError.restic(.wrongPassword, _) {
            throw SetupProblem.savedKeyDoesNotFit
        } catch {}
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
            // The saved key can be another one by now, if it was typed in again in the settings meanwhile.
            let secrets = prepared.secrets.merging([SecretName.recoveryKey: key.text]) { $1 }
            let new = Configuration(
                destination: prepared.destination, repositoryID: prepared.repositoryID,
                host: try ThisMac.id(), selection: selection)
            guard
                try self.connection(to: prepared.destination, secrets).repository(for: new) != nil
            else { throw DestinationNotConnected() }
            try SavedSettings.changing.withLock { _ in
                // Opening the place can take a while.
                guard try self.savedKey() == key else { throw SetupProblem.changedMeanwhile }
                try self.save(prepared, new, sizeLimit: sizeLimit)
            }
            self.prepared.withLock { $0 = nil }
            self.newKey.withLock { $0 = nil }
        }
    }

    /// - Parameter new: what a first setup saves. Otherwise only its place counts.
    private func save(_ prepared: Prepared, _ new: Configuration, sizeLimit: Int64?) throws {
        var settings = new
        if let first = try settingsOfFirst() {
            settings = settings.takingSharedSettings(from: first)
        }
        // Something that every backup would refuse has to come out now.
        try settings.applyingSelection(home: self.home, library: []).validate()
        // Both can have been prepared at the same time, on one disk or even with the same empty repository.
        if isUsedByOtherPlace(prepared.repositoryID) { throw RepositoryError.alreadyExists }
        if saved.other.isInUse, case .folder(let folder) = prepared.destination {
            guard case .here(let path) = try Volumes.locate(folder) else {
                throw DestinationNotConnected()
            }
            try refuseDiskInUse(URL(filePath: path))
        }

        try BackupLock.run(in: self.store) {
            do {
                if var old = try self.finishedSettings() {
                    // Only the place changes.
                    old.destination = settings.destination
                    old.repositoryID = settings.repositoryID
                    old.isTurnedOff = nil
                    settings = old
                }
            } catch is DamagedSettings {
                try self.store.putAside(FileName.config, now: .now)
            }
            // It belongs to the place, so one from before does not count.
            settings.sizeLimit = settings.destination.isDisk ? nil : sizeLimit
            settings.placeName = prepared.name
            try self.replaceSecrets(with: prepared.secrets)
            // One from another Mac or an earlier setup would say that there are backups. Removed first, so
            // that the new settings never go with it.
            try self.store.remove(FileName.status)
            try self.saved.save(settings)
        }
    }

    /// See ``Backend/enterKeysAgain(_:s3Keys:)``.
    public func enterKeysAgain(_ key: RecoveryKey, s3Keys: S3Keys?) async throws {
        try await onOwnThread { shouldStop in
            guard let settings = try self.saved.own() else { throw NotSetUp() }
            var typed = [SecretName.recoveryKey: key.text]
            if case .s3 = settings.destination {
                typed.merge(try Self.secrets(s3Keys)) { $1 }
            }
            var connection = self.connection(TypedSecrets(values: typed))
            connection.shouldStop = shouldStop
            guard try connection.repository(for: settings) != nil else {
                throw DestinationNotConnected()
            }
            try SavedSettings.changing.withLock { _ in
                // A new place that was set up meanwhile needs its own keys.
                guard let current = try self.saved.own(),
                    current.repositoryID == settings.repositoryID,
                    current.destination == settings.destination
                else { throw SetupProblem.changedMeanwhile }
                try self.replaceSecrets(with: typed)
            }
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
        _ = try settingsOfFirst()
        try createFolder()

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
        let name: String? =
            if case .folder(let folder) = new { Volumes.name(of: folder) } else { nil }
        prepared.withLock {
            $0 = Prepared(
                destination: destination, repositoryID: repositoryID, name: name, secrets: s3Secrets
            )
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
            try refuseDiskInUse(folder)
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
            isCopied = try saved.saved()?.repositoryID == id
        } catch is UnreadableFile {
            // Otherwise a second try of a new setup would refuse the repository of the first.
            isCopied = false
        }
        // That of the other place is empty too, until its first backup is finished.
        guard !isCopied, !isUsedByOtherPlace(id), try repository.snapshots().isEmpty else {
            throw RepositoryError.alreadyExists
        }
        return id
    }

    /// False if the settings of the other place cannot be read: then it gets no backups until it is set up again,
    /// and that compares the two as well.
    private func isUsedByOtherPlace(_ repositoryID: String) -> Bool {
        (try? saved.other.saved())?.repositoryID == repositoryID
    }

    // MARK: - Settings and keys

    /// See ``SavedSettings/finished()``.
    func finishedSettings() throws -> Configuration? { try saved.finished() }

    /// For the second place, those of the first one, which it needs. Otherwise nil.
    private func settingsOfFirst() throws -> Configuration? {
        guard place == .second else { return nil }
        guard let first = try saved.other.finished() else { throw NotSetUp() }
        if first.isTurnedOff == true { throw TurnedOff() }
        return first
    }

    /// Only the second place may not have one yet.
    private func createFolder() throws { _ = try JSONStore(folder: store.folder) }

    /// For the steps of a new setup, which is the way out if the settings are damaged.
    private func usableSettings() throws -> Configuration? {
        do { return try saved.own() } catch is DamagedSettings { return nil }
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
            // With one key for both places, there is only one to keep.
            let other = try keyOfOtherPlace()
            let key = other ?? RecoveryKey.random()
            try secrets.add(key.text, for: SecretName.recoveryKey)
            if other == nil { newKey.withLock { $0 = key } }
            return key
        } catch let failure as KeychainFailure {
            throw SetupProblem.unreadableKey(failure, in: place, isInUse: saved.isInUse)
        }
    }

    private func keyOfOtherPlace() throws -> RecoveryKey? {
        do {
            let key = try otherSecrets.secret(for: SecretName.recoveryKey)
            // Not the other way round: without a first place, the key of the second cannot be entered again.
            if key == nil, place == .second { throw SetupProblem.missingKeyOfFirstPlace }
            return try key.map(RecoveryKey.init(typed:))
        } catch let failure as KeychainFailure {
            throw SetupProblem.unreadableKeyOfOtherPlace(failure)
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

    static let changedMeanwhile = SetupProblem(
        "The backup place or its recovery key was changed meanwhile, so nothing was saved. Please try again."
    )

    static let savedKeyDoesNotFit = SetupProblem(
        "The recovery key in the keychain does not open the backups in this place, so it is not shown. Your "
            + "recovery sheet has the right one. Enter it again in Settings.")

    static let diskNeedsNoLimit = SetupProblem(
        "Your backups go to a disk now. It needs no size limit, because the disk itself is the limit."
    )

    static func noAccess(_ failure: POSIXFailure) -> SetupProblem {
        SetupProblem(
            "Backfetch cannot use this folder: \(String(cString: strerror(failure.code))). Choose another "
                + "one, or allow access in System Settings under Privacy & Security.")
    }

    static let missingKeyOfFirstPlace = SetupProblem(
        "The recovery key of your first backup place is no longer in the keychain. Enter it again in Settings "
            + "first, so that both places have the same one. It is on your recovery sheet.")

    static func unreadableKeyOfOtherPlace(_ failure: KeychainFailure) -> SetupProblem {
        SetupProblem(
            "Backfetch cannot read the recovery key of your other backup place (\(failure.status)). Unlock the "
                + "login keychain and try again. If that does not help, enter that key again in Settings first."
        )
    }

    /// - Parameter isInUse: whether the settings have this place. A key that a removed second place has left behind
    ///   cannot be entered again there.
    static func unreadableKey(
        _ failure: KeychainFailure, in place: Place, isInUse: Bool
    ) -> SetupProblem {
        let account =
            place == .first
            ? SecretName.recoveryKey : SecretName.inSecondPlace(SecretName.recoveryKey)
        return SetupProblem(
            "There is a recovery key from an earlier setup, but Backfetch cannot read it "
                + "(\(failure.status)). Unlock the login keychain and try again. If that does not help, "
                + (isInUse ? "enter the key again in Settings. If that does not help either, " : "")
                + "open the app Keychain Access, delete the entry “Backfetch” with the account "
                + "“\(account)”, and set up Backfetch again. Backups made with the old key can "
                + "then only be opened with its recovery sheet.")
    }
}
