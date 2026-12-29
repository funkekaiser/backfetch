import BackfetchCore
import Darwin
import Foundation
import Synchronization

/// Sets up a new destination, and has the keys typed in again. The public functions are those of ``Backend`` and
/// ``DestinationBackend``, which say what they promise.
///
/// Until ``finishSetup(keyGroups:selection:sizeLimit:)``, only the keychain remembers anything. So a setup that was broken
/// off begins again, and finds its empty repository by the key that opens it.
public final class Setup: Sendable {
    /// Our own folder.
    private let root: JSONStore
    /// Those of all destinations.
    private let secrets: any SecretStore
    private let restic: URL
    private let cacheDirectory: URL
    private let home: String
    private let questions: FolderQuestions
    private let confirmOwner: @Sendable () async throws -> Void
    /// Throws if the folder is on the disk of the home folder or of a destination in the list.
    private let refuseDiskInUse: @Sendable (URL) throws -> Void
    /// How many seconds creating a repository may take in all. restic itself tries for up to 15 minutes.
    private let limit: TimeInterval

    /// What `prepare` has got ready for the next steps.
    private struct Prepared {
        var destination: Destination
        var repositoryID: String
        /// The name of the disk, or nil for a server.
        var diskName: String?
        /// Its login, if it needs one. Not saved yet, because nothing would remove it again.
        var secrets: [String: String]
    }
    private let prepared = Mutex<Prepared?>(nil)
    /// The key that was made in this setup, until setup is finished. Only this one may anybody see.
    private let newKey = Mutex<RecoveryKey?>(nil)

    /// Creates a value. Nothing is started yet.
    ///
    /// - Parameters:
    ///   - root: our own folder.
    ///   - secrets: where the recovery key and the logins of all destinations are saved.
    ///   - restic: the restic program.
    ///   - cacheDirectory: restic's cache.
    ///   - home: the full path of the home folder.
    ///   - questions: only tests have their own.
    ///   - confirmOwner: returns if the user may see the key, see ``OwnerCheck``. Never left out, or a test could
    ///     ask a real question.
    init(
        root: JSONStore, secrets: any SecretStore, restic: URL,
        cacheDirectory: URL, home: String,
        questions: FolderQuestions? = nil, limit: TimeInterval = 120,
        refuseDiskInUse: (@Sendable (URL) throws -> Void)? = nil,
        confirmOwner: @escaping @Sendable () async throws -> Void
    ) {
        self.root = root
        self.secrets = secrets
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
                let settings = try? SavedSettings(root: root).current()
                for case .folder(let other) in (settings?.destinations ?? []).map(\.destination) {
                    try Volumes.refuseDisk(ofOther: other, for: $0)
                }
            }
    }

    // MARK: - The steps

    /// See ``Backend/sshKeys(host:port:)``.
    public func sshKeys(host: String, port: Int) async throws -> SSHKeys {
        try await onOwnThread { [root] _ in
            // First the server, because its address is what can be wrong.
            let server = try SSHSetup.scanHostKey(host: host, port: port)
            return SSHKeys(ours: try SSHSetup(folder: root.folder).publicKey(), server: server)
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
    public func filesSize(_ selection: Selection) async throws -> FilesSize {
        try await onOwnThread { [home, questions] shouldStop in
            let names = try Library.names(
                home: home, system: questions.system, limit: questions.limit,
                shouldStop: shouldStop)
            let (sources, exclusions) = try selection.sourcesAndExclusions(
                home: home, library: names)
            let scan = try ICloudScan(
                sources: sources, exclusions: exclusions,
                foldersToSplit: FilesSize.foldersToSplit(home: home), system: questions.system,
                limit: questions.limit, shouldStop: shouldStop)
            return FilesSize(
                selection: selection, bytes: scan.size,
                folders: scan.folderSizes.map { .init(path: $0, bytes: $1) },
                unmeasured: scan.folders + scan.unreadable.map(\.path))
        }
    }

    /// See ``Backend/roomOnDisk()``.
    public func roomOnDisk() async throws -> Int64? {
        guard let destination = prepared.withLock({ $0?.destination }) else {
            throw SetupProblem.noDestination
        }
        guard case .folder(let folder) = destination else { return nil }
        return try await onOwnThread { _ in
            guard case .here(let path) = try Volumes.locate(folder) else {
                throw DestinationNotConnected()
            }
            return Volumes.space(at: path)?.room
        }
    }

    /// See ``Backend/newRecoverySheet()``.
    public func newRecoverySheet() async throws -> RecoverySheet {
        guard let destination = prepared.withLock({ $0?.destination }) else {
            throw SetupProblem.noDestination
        }
        let key = try await onOwnThread { _ in try self.savedKey() }
        // Not only if there are settings: they can be damaged or deleted, and backups have this key all the same.
        // The saved key can be an old one again, if it was entered in the settings meanwhile.
        if newKey.withLock({ $0 }) != key { try await confirmOwner() }
        return try await sheet(for: destination, key: key)
    }

    /// See ``DestinationBackend/recoverySheet()``.
    func recoverySheet(for destination: SavedDestination) async throws -> RecoverySheet {
        let key = try await onOwnThread { _ in try self.savedKey() }
        try await onOwnThread { try self.refuseWrongKey(key, for: destination, shouldStop: $0) }
        try await confirmOwner()
        return try await sheet(for: destination.destination, key: key)
    }

    private func sheet(
        for destination: Destination, key: RecoveryKey
    ) async throws -> RecoverySheet {
        try await onOwnThread { _ in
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

    /// Setup with damaged settings makes another key if the saved one is lost, and it may never be finished. A sheet
    /// with that key would not open the backups in the settings.
    ///
    /// Any other problem, such as no connection, is no reason to keep the key from its owner.
    private func refuseWrongKey(
        _ key: RecoveryKey, for destination: SavedDestination,
        shouldStop: @escaping @Sendable () -> String?
    ) throws {
        do {
            let connection = try savedConnection(to: destination.id, secrets)
            guard
                let runner = try connection.runner(
                    for: destination.destination, password: key.text)
            else { return }
            var repository = Repository(restic: runner)
            repository.shouldStop = shouldStop
            try repository.open()
        } catch RepositoryError.restic(.wrongPassword, _) {
            throw SetupProblem.savedKeyDoesNotFit
        } catch {}
    }

    /// Checks the three groups and adds the destination to the list. Does not turn on its hourly backups.
    /// See ``Backend/finishSetup(keyGroups:selection:sizeLimit:)``.
    func finishSetup(
        keyGroups: [Int: String], selection: Selection, sizeLimit: Int64?
    ) async throws -> UUID {
        try await onOwnThread { _ in
            guard let prepared = self.prepared.withLock({ $0 }) else {
                throw SetupProblem.noDestination
            }
            // Read again, because the backups will need this one, and not the one in our memory.
            let key = try self.savedKey()
            try key.confirm(keyGroups)
            let new = SavedDestination(
                destination: prepared.destination, repositoryID: prepared.repositoryID,
                diskName: prepared.diskName, sizeLimit: sizeLimit)
            // The saved key can be another one by now, if it was typed in again in the settings meanwhile.
            let secrets = prepared.secrets.merging([SecretName.recoveryKey: key.text]) { $1 }
            let empty = BackupSettings(host: try ThisMac.id(), selection: selection)
            guard
                try self.connection(to: prepared.destination, secrets)
                    .repository(for: empty.configuration(for: new)) != nil
            else { throw DestinationNotConnected() }
            try SavedSettings.changing.withLock { _ in
                // Opening it can take a while.
                guard try self.savedKey() == key else { throw SetupProblem.changedMeanwhile }
                try self.add(new, login: prepared.secrets, toListOr: empty)
            }
            self.prepared.withLock { $0 = nil }
            self.newKey.withLock { $0 = nil }
            return new.id
        }
    }

    /// Adds the destination. It is in the list as soon as the settings are saved, and not at all before that. Its folder
    /// and its job follow, and the hourly repair makes them if this is cut short.
    ///
    /// - Parameter empty: what counts if there is no destination in the list yet. Otherwise, only what is left out in it is
    ///   added to what all of them leave out.
    private func add(
        _ new: SavedDestination, login: [String: String], toListOr empty: BackupSettings
    ) throws {
        var settings = empty
        do {
            if let current = try saved.current(), !current.destinations.isEmpty {
                // Its backups would not start.
                if current.isTurnedOff == true { throw TurnedOff() }
                settings = current
                // Together with the new destination, so that a setup that is broken off changes nothing.
                let leftOut = empty.selection?.leftOut ?? []
                if settings.selection == nil, !leftOut.isEmpty {
                    throw SetupProblem.cannotLeaveOutMore
                }
                for path in leftOut { try settings.selection?.leaveOut(path, home: home) }
            } else {
                settings.opensAtLogin = try saved.current()?.opensAtLogin
            }
        } catch is DamagedSettings {
            if try root.has(FileName.config) { try root.keepCopy(of: FileName.config, now: .now) }
        }
        // Two setups can have been under way at the same time, on one disk or even with the same empty repository.
        if isListed(new.repositoryID) { throw RepositoryError.alreadyExists }
        if case .folder(let folder) = new.destination {
            guard case .here(let path) = try Volumes.locate(folder) else {
                throw DestinationNotConnected()
            }
            try refuseDiskInUse(URL(filePath: path))
        }
        settings.add(new)
        // Something that every backup would refuse has to come out now.
        try settings.configuration(for: new).applyingSelection(home: home, library: []).validate()

        let secrets = secrets.entries(of: new.id)
        do {
            // First, so that a destination in the list always has its login.
            for (name, secret) in login { try secrets.add(secret, for: name) }
            try saved.save(settings)
        } catch {
            // It can be in the list even so, if only waiting for the disk of this Mac has failed.
            if (try? saved.current()).map({ $0[id: new.id] == nil }) ?? false {
                for name in login.keys { try? secrets.remove(name) }
            }
            throw error
        }
    }

    /// See ``DestinationBackend/enterKeysAgain(_:s3Keys:)``.
    func enterKeysAgain(_ key: RecoveryKey?, s3Keys: S3Keys?, for id: UUID) async throws {
        try await onOwnThread { shouldStop in
            let (settings, destination) = try self.listed(id)
            var typed: [String: String] = [:]
            if let key { typed[SecretName.recoveryKey] = key.text }
            if case .s3 = destination.destination, let s3Keys {
                typed.merge(try Self.secrets(s3Keys)) { $1 }
            }
            let secrets = self.secrets.entries(of: id)
            var connection = try self.savedConnection(to: id, self.secrets)
            connection.secrets = TypedSecrets(values: typed, saved: secrets)
            connection.shouldStop = shouldStop
            guard
                try connection.repository(for: settings.configuration(for: destination)) != nil
            else { throw DestinationNotConnected() }
            try SavedSettings.changing.withLock { _ in
                // The destination can have been removed meanwhile.
                _ = try self.listed(id)
                for (name, secret) in typed {
                    // Backups to other destinations may be reading it at this moment.
                    if (try? secrets.secret(for: name)) == secret { continue }
                    // Removing works even if macOS no longer lets us read the old one.
                    try secrets.remove(name)
                    try secrets.add(secret, for: name)
                }
            }
        }
    }

    private func listed(_ id: UUID) throws -> (BackupSettings, SavedDestination) {
        guard let settings = try saved.current() else { throw NotSetUp() }
        guard let destination = settings[id: id] else { throw UnknownDestination() }
        return (settings, destination)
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

    /// To a destination in the list, with our own SSH key.
    private func savedConnection(to id: UUID, _ secrets: any SecretStore) throws -> Connection {
        try saved.connection(
            to: id, secrets: secrets, restic: restic, cacheDirectory: cacheDirectory)
    }

    /// To a place that is not in the list, or not yet.
    private func connection(
        to destination: Destination, _ secrets: [String: String]
    ) throws -> Connection {
        var connection = Connection(
            store: root, secrets: TypedSecrets(values: secrets), restic: restic,
            cacheDirectory: cacheDirectory)
        if case .sftp = destination {
            // ssh finds the host key of the server there.
            connection.store = try JSONStore(folder: root.folder.appending(path: "other-server"))
            connection.keyFolder = ".."
        }
        return connection
    }

    // MARK: - Creating the repository

    private func prepare(
        _ new: NewDestination, shouldStop: @escaping @Sendable () -> String?
    ) throws {
        // If this fails, the setup must not go on with an earlier destination.
        prepared.withLock { $0 = nil }
        if let settings = try usableSettings(), !settings.destinations.isEmpty,
            settings.isTurnedOff == true
        {
            throw TurnedOff()
        }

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
                destination: destination, repositoryID: repositoryID, diskName: name,
                secrets: s3Secrets)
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
            // Now, because creating the repository could stop halfway, and nobody could use that folder again.
            if Volumes.space(at: folder.path)?.isBelowMargin == true {
                throw SetupProblem.diskIsFull()
            }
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
        // That of another destination is empty too, until its first backup is finished.
        guard !isListed(id), try repository.snapshots().isEmpty else {
            throw RepositoryError.alreadyExists
        }
        return id
    }

    /// Whether a destination in the list has this repository. Also if settings and key have come along from another Mac,
    /// which still uses it.
    ///
    /// False if the settings cannot be read. Otherwise a second try of a new setup would refuse the repository of
    /// the first.
    private func isListed(_ repositoryID: String) -> Bool {
        (try? saved.saved())?.destinations.contains { $0.repositoryID == repositoryID } ?? false
    }

    // MARK: - Settings and keys

    private var saved: SavedSettings { SavedSettings(root: root) }

    /// For the steps of a new setup, which is the way out if the settings are damaged.
    private func usableSettings() throws -> BackupSettings? {
        do { return try saved.current() } catch is DamagedSettings { return nil }
    }

    private func savedKey() throws -> RecoveryKey {
        guard let text = try secrets.secret(for: SecretName.recoveryKey) else {
            throw MissingSecret.recoveryKey
        }
        return try RecoveryKey(typed: text)
    }

    /// Never replaces a key, not even one that cannot be read: there may be a backup that needs it.
    private func savedOrNewKey() throws -> RecoveryKey {
        do {
            return try savedKey()
        } catch is MissingSecret {
            // Only the user has the one that opens those backups.
            if let settings = try usableSettings(), !settings.destinations.isEmpty {
                throw SetupProblem.missingKey
            }
            let key = RecoveryKey.random()
            try secrets.add(key.text, for: SecretName.recoveryKey)
            newKey.withLock { $0 = key }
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

}

/// What the user has typed in, to try it before it is saved.
private struct TypedSecrets: SecretStore {
    var values: [String: String]
    /// For those that the user has not typed in, or nil if there are no others.
    var saved: (any SecretStore)?

    func secret(for account: String) throws -> String? {
        try values[account] ?? saved?.secret(for: account)
    }
    func add(_ secret: String, for account: String) throws { throw SecretExists(account: account) }
    func remove(_ account: String) throws { throw SecretExists(account: account) }
}

/// Why setup cannot go on, with an explanation for the user.
public struct SetupProblem: DetailedError, Equatable {
    /// What is wrong and what to do about it.
    public let description: String
    /// What macOS said.
    public let details: String?

    init(_ description: String, details: String? = nil) {
        self.description = description
        self.details = details
    }

    static let noDestination = SetupProblem("First choose where the backups go.")
    static let diskIsGone = SetupProblem(
        "This disk is no longer connected. Connect it and choose the folder again.")
    static let notWritable = SetupProblem(
        "Nothing can be saved in this folder. Choose one that you are allowed to change.")
    static let unfinishedRepository = SetupProblem(
        "This folder contains a part of a backup that cannot be used. It was not changed. Choose another, "
            + "empty folder.")

    static let noBackup = SetupProblem(
        "There is no backup in this location. Compare it with your recovery sheet. On a disk, choose the "
            + "backup folder itself, which contains a file named “config”.")

    static let changedMeanwhile = SetupProblem(
        "The recovery key was changed meanwhile, so nothing was saved. Please try again."
    )

    static let savedKeyDoesNotFit = SetupProblem(
        "The recovery key in the keychain does not open the backups in this location, so it is not shown. "
            + "Your recovery sheet has the right one. Enter it again in Settings.")

    static let cannotLeaveOutMore = SetupProblem(
        "Nothing was saved, because nothing more can be left out here. Your settings have a fixed list of files. Go back, "
            + "and take off the list what you have added.")

    static let diskNeedsNoLimit = SetupProblem(
        "These backups go to a disk. It needs no size limit, because the disk itself is the limit."
    )

    static func noAccess(_ failure: POSIXFailure) -> SetupProblem {
        switch failure.code {
        case ENOSPC, EDQUOT: diskIsFull(details: failure.words)
        case ENOENT:
            SetupProblem(
                "Backfetch does not find this folder. If it is on another disk, connect that. Then choose the "
                    + "folder again.", details: failure.words)
        case EROFS:
            SetupProblem(
                "Nothing can be saved here, because macOS can only read this disk. Choose another folder or disk.",
                details: failure.words)
        default:
            SetupProblem(
                "Backfetch cannot use this folder. Choose another one, or allow access in System Settings under "
                    + "Privacy & Security.", details: failure.words)
        }
    }

    static func diskIsFull(details: String? = nil) -> SetupProblem {
        SetupProblem(
            "This disk is full, so there is no room for backups. Nothing was changed. Choose another disk, or delete "
                + "files on this one and empty the Trash. Then try again.", details: details)
    }

    static let missingKey = SetupProblem(
        "The recovery key is no longer in the keychain. Enter it again in Settings first, so that all locations "
            + "have the same one. It is on your recovery sheet.")

    static func unreadableKey(_ failure: KeychainFailure) -> SetupProblem {
        SetupProblem(
            "There is a recovery key from an earlier setup, but Backfetch cannot read it. "
                + "Unlock the login keychain and try again. If that does not help, "
                + "enter the key again in Settings. If you have no backup location there, "
                + "open the app Keychain Access, delete the entry “Backfetch” with the account "
                + "“\(SecretName.recoveryKey)”, and set up Backfetch again. Backups made with the old key can "
                + "then only be opened with its recovery sheet.", details: failure.details)
    }
}
