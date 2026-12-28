import BackfetchCore
import Foundation
import Synchronization

/// Does what ``Backend`` describes, on this Mac.
public struct LiveBackend: Backend {
    /// Our folder with the configuration, the status and the lock.
    public var store: JSONStore
    /// Where the recovery key and the storage keys are.
    public var secrets: any SecretStore
    /// The restic program.
    public var restic: URL
    /// restic's cache.
    public var cacheDirectory: URL
    /// Starts and stops the backups.
    public var launchJob: LaunchJob
    /// The full path of the home folder.
    public let home: String
    /// The same one in all copies of this value, because it remembers the destination between two steps.
    private let setup: Setup
    /// Only one change of the background job or the settings at a time, or a repair that has begun could undo
    /// ``turnOff()``.
    private static let changingJob = Mutex(())

    /// Creates a value. Nothing is started yet. `confirmOwner` returns if the user may see the recovery key, see
    /// ``OwnerCheck``.
    public init(
        store: JSONStore, secrets: any SecretStore, restic: URL, cacheDirectory: URL,
        launchJob: LaunchJob, home: String,
        confirmOwner: @escaping @Sendable () async throws -> Void
    ) {
        self.init(
            store: store, secrets: secrets, restic: restic, cacheDirectory: cacheDirectory,
            launchJob: launchJob, home: home,
            setup: Setup(
                store: store, secrets: secrets, restic: restic, cacheDirectory: cacheDirectory,
                home: home, confirmOwner: confirmOwner))
    }

    /// For tests.
    init(
        store: JSONStore, secrets: any SecretStore, restic: URL, cacheDirectory: URL,
        launchJob: LaunchJob, home: String, setup: Setup
    ) {
        self.store = store
        self.secrets = secrets
        self.restic = restic
        self.cacheDirectory = cacheDirectory
        self.launchJob = launchJob
        self.home = home
        self.setup = setup
    }

    // MARK: - Backups

    /// See ``Backend/situation()``.
    public func situation() async throws -> Situation {
        guard let settings = try await settings() else { return .notSetUp }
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
            try Self.changingJob.withLock { _ in
                guard let settings = try setup.finishedSettings() else { throw NotSetUp() }
                if settings.isTurnedOff == true { throw TurnedOff() }
                try startBackup()
            }
        }
    }

    private func startBackup() throws {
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
            try Self.changingJob.withLock { _ in
                guard let settings = try setup.finishedSettings() else { return }
                if settings.isTurnedOff == true { return try removeJobs() }
                // The backups do not depend on whether this works.
                let login = Result { try launchJob.setOpensAtLogin(settings.opensAtLogin ?? true) }
                try launchJob.repair(store: store)
                try login.get()
            }
        }
    }

    /// See ``Backend/turnOff()``.
    public func turnOff() async throws {
        try await onOwnThread { _ in
            try Self.changingJob.withLock { _ in
                guard var settings = try setup.finishedSettings() else { throw NotSetUp() }
                // First, so that no new backup starts, whatever goes wrong below.
                settings.isTurnedOff = true
                try store.write(settings, to: FileName.config)
                try removeJobs()
            }
        }
    }

    private func removeJobs() throws {
        let login = Result { try launchJob.setOpensAtLogin(false) }
        try launchJob.remove()
        try login.get()
    }

    /// See ``Backend/turnOn()``.
    public func turnOn() async throws {
        try await onOwnThread { _ in
            try Self.changingJob.withLock { _ in
                guard var settings = try setup.finishedSettings() else { throw NotSetUp() }
                // First, so that the app opens and does the rest if this is cut short after the next line.
                let login = Result { try launchJob.setOpensAtLogin(settings.opensAtLogin ?? true) }
                settings.isTurnedOff = nil
                try store.write(settings, to: FileName.config)
                try startBackup()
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
    private func beginYear() {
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
                try Self.changingJob.withLock { _ in
                    try launchJob.setOpensAtLogin(
                        setup.finishedSettings()?.opensAtLogin ?? true)
                    // Also starts the first backup, because one is due.
                    try launchJob.install()
                }
            } catch {
                throw HourlyBackupsOff(reason: "\(error)")
            }
        }
    }

    /// See ``Backend/enterKeysAgain(_:s3Keys:)``.
    public func enterKeysAgain(_ key: RecoveryKey, s3Keys: S3Keys?) async throws {
        try await setup.enterKeysAgain(key, s3Keys: s3Keys)
    }

    // MARK: - Settings

    /// See ``Backend/settings()``.
    public func settings() async throws -> Configuration? {
        try setup.finishedSettings()
    }

    /// See ``Backend/change(_:)``.
    public func change(_ selection: Selection) async throws {
        try await changeSettings { settings in
            settings.selection = selection
            // From now on, they follow from the selection.
            settings.sources = []
            settings.exclusions = []
        }
    }

    /// See ``Backend/setSizeLimit(_:)``.
    public func setSizeLimit(_ bytes: Int64) async throws {
        try await changeSettings { settings in
            // The place can have changed while the window was open.
            guard !settings.destination.isDisk else { throw SetupProblem.diskNeedsNoLimit }
            settings.sizeLimit = bytes
        }
    }

    /// See ``Backend/setOpensAtLogin(_:)``.
    public func setOpensAtLogin(_ isOn: Bool) async throws {
        try await changeSettings { settings in
            // First what can be refused. If the settings are not saved, the next repair puts it back.
            if settings.isTurnedOff != true { try launchJob.setOpensAtLogin(isOn) }
            settings.opensAtLogin = isOn
        }
    }

    /// Changes only what `change` changes. One after the other, or two changes at once could undo each other, such
    /// as ``turnOff()``.
    private func changeSettings(
        _ change: @escaping @Sendable (inout Configuration) throws -> Void
    ) async throws {
        try await onOwnThread { _ in
            try Self.changingJob.withLock { _ in
                guard var settings = try setup.finishedSettings() else { throw NotSetUp() }
                try change(&settings)
                try store.write(settings, to: FileName.config)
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
        ) { [setup] in
            guard let settings = try setup.finishedSettings() else { throw NotSetUp() }
            return settings
        }
    }
}
