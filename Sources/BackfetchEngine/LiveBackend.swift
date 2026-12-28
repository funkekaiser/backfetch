import BackfetchCore
import Foundation

/// Does what ``Backend`` describes, on this Mac and for one ``Place``.
///
/// What both places share is the same through either: what is backed up, opening at login, and turning off.
public struct LiveBackend: Backend {
    /// Where these backups go.
    public let place: Place
    /// The folder of the place, with the configuration, the status and the lock. That of the second one is only
    /// created by its setup.
    public let store: JSONStore
    /// Where the recovery key and the storage keys of the place are.
    public let secrets: any SecretStore
    private let secretsOfSecond: any SecretStore
    /// The restic program.
    public var restic: URL
    /// restic's cache.
    public var cacheDirectory: URL
    /// Starts and stops the backups to the place.
    public var launchJob: LaunchJob
    /// The full path of the home folder.
    public let home: String
    /// The same one in all copies of this value, because it remembers the destination between two steps.
    private let setup: Setup

    /// Creates a value. Nothing is started yet.
    ///
    /// - Parameters:
    ///   - place: `store`, `secrets` and `launchJob` are the same for both places.
    ///   - store: our own folder.
    ///   - confirmOwner: returns if the user may see the recovery key, see ``OwnerCheck``.
    public init(
        place: Place = .first,
        store: JSONStore, secrets: any SecretStore, restic: URL, cacheDirectory: URL,
        launchJob: LaunchJob, home: String,
        confirmOwner: @escaping @Sendable () async throws -> Void
    ) {
        self.init(
            place: place, store: store, secrets: secrets, restic: restic,
            cacheDirectory: cacheDirectory,
            launchJob: launchJob, home: home,
            setup: Setup(
                place: place, store: store, secrets: secrets, restic: restic,
                cacheDirectory: cacheDirectory,
                home: home, confirmOwner: confirmOwner))
    }

    /// For tests.
    init(
        place: Place = .first,
        store: JSONStore, secrets: any SecretStore, restic: URL, cacheDirectory: URL,
        launchJob: LaunchJob, home: String, setup: Setup
    ) {
        self.place = place
        self.store = SavedSettings(store: store, place: .first).of(place).store
        self.secrets = secrets.entries(of: place)
        secretsOfSecond = secrets.entries(of: .second)
        self.restic = restic
        self.cacheDirectory = cacheDirectory
        self.launchJob = launchJob.of(place)
        self.home = home
        self.setup = setup
    }

    private var saved: SavedSettings { SavedSettings(store: store, place: place) }

    // MARK: - Backups

    /// See ``Backend/situation()``.
    public func situation() async throws -> Situation {
        let settings: Configuration?
        do { settings = try saved.finished() } catch let error as DamagedSettings {
            // While Backfetch is turned off, that can wait like every other problem.
            if error.place == .second, try saved.of(.first).finished()?.isTurnedOff == true {
                return .turnedOff(nil)
            }
            throw error
        }
        guard let settings else { return .notSetUp }
        // Before the status, which the job saves before it lets go of the lock. The other way round, the end of
        // a backup in between would go unnoticed.
        let isRunning = try BackupLock.isHeld(in: store)
        if settings.isTurnedOff == true, !isRunning {
            return .turnedOff(try? store.read(Status.self, from: FileName.status) ?? Status())
        }
        let status: Status
        do {
            status = try store.read(Status.self, from: FileName.status) ?? Status()
        } catch let error as UnreadableFile {
            throw UnreadableStatus(reason: "\(error)")
        }
        guard isRunning else { return .idle(status) }
        // It is only for showing, and gone at the end of a backup.
        let progress = try? store.read(BackupProgress.self, from: FileName.progress)
        return .running(progress, status)
    }

    /// See ``Backend/backUpNow()``.
    public func backUpNow() async throws {
        try await onOwnThread { _ in
            try SavedSettings.changing.withLock { _ in
                guard let settings = try saved.finished() else { throw NotSetUp() }
                if settings.isTurnedOff == true { throw TurnedOff() }
                try startBackup(to: place)
            }
        }
    }

    private func startBackup(to place: Place) throws {
        let store = saved.of(place).store
        let launchJob = launchJob.of(place)
        if try BackupLock.isHeld(in: store) { return }
        try BackupRequest.make(in: store)
        do {
            // To install the job starts it too.
            if try !launchJob.repair(store: store) { try launchJob.start() }
        } catch {
            // Or a later start of the job would take an old wish for a new one.
            _ = try? BackupRequest.take(from: store)
            throw error
        }
    }

    /// See ``Backend/stop()``.
    public func stop() async throws {
        try await onOwnThread { _ in try launchJob.stop() }
    }

    /// See ``Backend/repairBackgroundJob()``.
    public func repairBackgroundJob() async throws {
        try await onOwnThread { _ in
            try SavedSettings.changing.withLock { _ in
                guard let settings = try saved.finished() else {
                    // Its job can still be there, if Terminal repaired it just while the place was being
                    // removed. It could only fail every hour.
                    if place == .second, launchJob.hasFile { try launchJob.remove() }
                    return
                }
                if settings.isTurnedOff == true { return try removeJobs() }
                // The backups do not depend on whether this works.
                let login = Result {
                    if place == .first {
                        try launchJob.setOpensAtLogin(settings.opensAtLogin ?? true)
                    }
                }
                try launchJob.repair(store: store)
                try login.get()
            }
        }
    }

    /// See ``Backend/turnOff()``.
    public func turnOff() async throws {
        try await onOwnThread { _ in
            try SavedSettings.changing.withLock { _ in
                guard var settings = try saved.of(.first).finished() else { throw NotSetUp() }
                // First, so that no new backup starts, whatever goes wrong below.
                settings.isTurnedOff = true
                try saved.of(.first).save(settings)
                try removeJobs()
            }
        }
    }

    private func removeJobs() throws {
        // Each is tried, whatever goes wrong with the others.
        let login = Result { try launchJob.setOpensAtLogin(false) }
        let second = Result {
            if saved.of(.second).isThere { try launchJob.of(.second).remove() }
        }
        try launchJob.of(.first).remove()
        try second.get()
        try login.get()
    }

    /// See ``Backend/turnOn()``.
    public func turnOn() async throws {
        try await onOwnThread { _ in
            try SavedSettings.changing.withLock { _ in
                guard var settings = try saved.of(.first).finished() else { throw NotSetUp() }
                // First, so that the app opens and does the rest if this is cut short after the next line.
                let login = Result { try launchJob.setOpensAtLogin(settings.opensAtLogin ?? true) }
                settings.isTurnedOff = nil
                try saved.of(.first).save(settings)
                // Settings of the second place that cannot be used are shown there.
                let hasSecond = (try? saved.of(.second).finished()) != nil
                let second = Result { if hasSecond { try startBackup(to: .second) } }
                try startBackup(to: .first)
                try second.get()
                try login.get()
            }
        }
    }

    // MARK: - Setup

    /// See ``Backend/sshKeys(host:port:)``.
    public func sshKeys(host: String, port: Int) async throws -> SSHKeys {
        try await setup.sshKeys(host: host, port: port)
    }

    /// See ``Backend/prepare(_:)``.
    public func prepare(_ destination: NewDestination) async throws {
        try await setup.prepare(destination)
    }

    /// See ``Backend/askForFolders(_:)``.
    public func askForFolders(_ scope: Selection.Scope) async throws -> [FolderAccess] {
        try await setup.askForFolders(scope)
    }

    /// See ``Backend/filesSize(_:)``.
    public func filesSize(_ selection: Selection) async throws -> Int64 {
        try await setup.filesSize(selection)
    }

    /// See ``Backend/recoverySheet(forSetup:)``.
    public func recoverySheet(forSetup: Bool) async throws -> RecoverySheet {
        let sheet = try await setup.recoverySheet(forSetup: forSetup)
        if !forSetup { beginYear() }
        return sheet
    }

    /// See ``Backend/sheetReminder()``.
    public func sheetReminder() async throws -> SheetReminder? {
        try store.read(SheetReminder.self, from: FileName.sheetReminder)
    }

    /// See ``Backend/save(_:)``.
    public func save(_ reminder: SheetReminder) async throws {
        try store.write(reminder, to: FileName.sheetReminder)
    }

    /// If it cannot be saved, the question only comes too early. That must not get in the way of the sheet.
    ///
    /// With two places, the question is about both sheets, so having seen one is no answer.
    private func beginYear() {
        guard place == .first, !saved.other.isInUse else { return }
        try? store.write(SheetReminder(seen: .now), to: FileName.sheetReminder)
    }

    /// See ``Backend/finishSetup(keyGroups:selection:sizeLimit:)``.
    public func finishSetup(
        keyGroups: [Int: String], selection: Selection, sizeLimit: Int64?
    ) async throws {
        try await setup.finishSetup(
            keyGroups: keyGroups, selection: selection, sizeLimit: sizeLimit)
        beginYear()
        try await onOwnThread { _ in
            do {
                try SavedSettings.changing.withLock { _ in
                    if place == .first {
                        try launchJob.setOpensAtLogin(saved.finished()?.opensAtLogin ?? true)
                    }
                    // Also starts the first backup, because one is due.
                    try launchJob.install()
                }
            } catch {
                throw HourlyBackupsOff(reason: "\(error)", place: place)
            }
        }
    }

    /// See ``Backend/enterKeysAgain(_:s3Keys:)``.
    public func enterKeysAgain(_ key: RecoveryKey, s3Keys: S3Keys?) async throws {
        try await setup.enterKeysAgain(key, s3Keys: s3Keys)
    }

    /// See ``Backend/removeSecondPlace()``.
    public func removeSecondPlace() async throws {
        try await onOwnThread { _ in
            try SavedSettings.changing.withLock { _ in
                let second = saved.of(.second)
                if second.isThere {
                    // First, or it would look as if there were no second place, although its job still runs.
                    try launchJob.of(.second).remove()
                    try BackupLock.run(in: second.store) {
                        try second.store.remove(FileName.config)
                    }
                }
                try second.store.remove(FileName.status)
                for name in [SecretName.s3KeyID, SecretName.s3Secret] {
                    try secretsOfSecond.remove(name)
                }
            }
        }
    }

    // MARK: - Settings

    /// See ``Backend/settings()``.
    public func settings() async throws -> Configuration? {
        try saved.finished()
    }

    /// See ``Backend/change(_:)``.
    public func change(_ selection: Selection) async throws {
        try await changeSettings(of: .first) { settings in
            settings.selection = selection
            // From now on, they follow from the selection.
            settings.sources = []
            settings.exclusions = []
        }
    }

    /// See ``Backend/setSizeLimit(_:)``.
    public func setSizeLimit(_ bytes: Int64) async throws {
        try await changeSettings(of: place) { settings in
            // The place can have changed while the window was open.
            guard !settings.destination.isDisk else { throw SetupProblem.diskNeedsNoLimit }
            settings.sizeLimit = bytes
        }
    }

    /// See ``Backend/setOpensAtLogin(_:)``.
    public func setOpensAtLogin(_ isOn: Bool) async throws {
        try await changeSettings(of: .first) { settings in
            // First what can be refused. If the settings are not saved, the next repair puts it back.
            if settings.isTurnedOff != true { try launchJob.setOpensAtLogin(isOn) }
            settings.opensAtLogin = isOn
        }
    }

    /// Changes only what `change` changes.
    private func changeSettings(
        of place: Place, _ change: @escaping @Sendable (inout Configuration) throws -> Void
    ) async throws {
        try await onOwnThread { _ in
            try SavedSettings.changing.withLock { _ in
                guard var settings = try saved.of(place).finished() else { throw NotSetUp() }
                try change(&settings)
                try saved.of(place).save(settings)
            }
        }
    }

    // MARK: - Restoring

    /// See ``Backend/openExisting(_:key:)``.
    public func openExisting(
        _ place: NewDestination, key: RecoveryKey
    ) async throws -> any StoredBackups {
        try await setup.openExisting(place, key: key)
    }

    /// See ``StoredBackups/snapshots()``.
    public func snapshots() async throws -> [Snapshot] { try await ownBackups.snapshots() }

    /// See ``StoredBackups/files(in:folder:)``.
    public func files(in snapshotID: String, folder: String) async throws -> [BackedUpItem] {
        try await ownBackups.files(in: snapshotID, folder: folder)
    }

    /// See ``StoredBackups/versions(of:in:onProgress:)``.
    public func versions(
        of path: String, in snapshots: [Snapshot],
        onProgress: @escaping @Sendable (SearchProgress) -> Void
    ) async throws -> FileVersions {
        try await ownBackups.versions(of: path, in: snapshots, onProgress: onProgress)
    }

    /// See ``StoredBackups/restore(_:from:into:onProgress:)``.
    public func restore(
        _ paths: [String], from snapshotID: String, into folder: URL,
        onProgress: @escaping @Sendable (RestoreProgress) -> Void
    ) async throws -> RestoreResult {
        try await ownBackups.restore(
            paths, from: snapshotID, into: folder, onProgress: onProgress)
    }

    private var ownBackups: OpenedBackups {
        OpenedBackups(
            connection: Connection(
                store: store, secrets: secrets, restic: restic, cacheDirectory: cacheDirectory),
            mayLock: true
        ) { [saved] in
            guard let settings = try saved.own() else { throw NotSetUp() }
            return settings
        }
    }
}
