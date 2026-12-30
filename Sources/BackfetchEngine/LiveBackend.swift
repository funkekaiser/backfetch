import BackfetchCore
import Foundation

/// Does what ``Backend`` describes, on this Mac.
public struct LiveBackend: Backend {
    /// Our own folder, with the settings.
    public let root: JSONStore
    /// Where the recovery key and the logins are.
    public let secrets: any SecretStore
    /// The restic program.
    public var restic: URL
    /// restic's cache.
    public var cacheDirectory: URL
    /// Starts and stops the backups.
    public var launchJobs: LaunchJobs
    /// The full path of the home folder.
    public let home: String
    /// The same one in all copies of this value, because it remembers the destination between two steps.
    let setup: Setup
    /// Where the volumes with the backups are mounted.
    var volumes = BackupVolume.usualParent
    /// Tests must not open anything in Finder.
    var hidesVolumes = false

    var saved: SavedSettings { SavedSettings(root: root) }

    /// Creates a value. Nothing is started yet.
    ///
    /// - Parameter confirmOwner: returns if the user may see the recovery key, see ``OwnerCheck``.
    public init(
        root: JSONStore, secrets: any SecretStore, restic: URL, cacheDirectory: URL,
        launchJobs: LaunchJobs, home: String,
        confirmOwner: @escaping @Sendable () async throws -> Void
    ) {
        self.init(
            root: root, secrets: secrets, restic: restic, cacheDirectory: cacheDirectory,
            launchJobs: launchJobs, home: home,
            setup: Setup(
                root: root, secrets: secrets, restic: restic, cacheDirectory: cacheDirectory,
                home: home, confirmOwner: confirmOwner))
    }

    /// For tests.
    init(
        root: JSONStore, secrets: any SecretStore, restic: URL, cacheDirectory: URL,
        launchJobs: LaunchJobs, home: String, setup: Setup
    ) {
        self.root = root
        self.secrets = secrets
        self.restic = restic
        self.cacheDirectory = cacheDirectory
        self.launchJobs = launchJobs
        self.home = home
        self.setup = setup
        // At the start, because it can no longer be found out once the app was updated. Whoever starts restic gets the error.
        _ = try? ResticSignature.ofThisApp()
    }

    /// See ``Backend/destination(_:)``.
    public func destination(_ id: UUID) -> any DestinationBackend { live(id) }

    /// The same, for the parts of the program that need more than the windows.
    public func live(_ id: UUID) -> LiveDestination { LiveDestination(backend: self, id: id) }

    // MARK: - Settings

    /// See ``Backend/settings()``.
    public func settings() async throws -> BackupSettings? { try saved.current() }

    /// See ``Backend/change(_:)``.
    public func change(_ selection: Selection) async throws {
        try await onOwnThread { _ in
            try saved.change { settings in
                settings.selection = selection
                // From now on, they follow from the selection.
                settings.sources = []
                settings.exclusions = []
            }
        }
    }

    /// See ``Backend/setOpensAtLogin(_:)``.
    public func setOpensAtLogin(_ isOn: Bool) async throws {
        try await onOwnThread { _ in
            try saved.change { settings in
                // First what can be refused. If the settings are not saved, the next repair puts it back.
                if settings.isTurnedOff != true { try launchJobs.setOpensAtLogin(isOn) }
                settings.opensAtLogin = isOn
            }
        }
    }

    /// See ``Backend/turnOff()``.
    public func turnOff() async throws {
        try await onOwnThread { _ in
            try SavedSettings.changing.withLock { _ in
                guard var settings = try saved.current() else { throw NotSetUp() }
                // First, so that no new backup starts, whatever goes wrong below. Also not one that is waiting.
                settings.isTurnedOff = true
                try saved.save(settings)
                try Self.each(
                    settings.destinations.map { destination in
                        { try launchJobs.remove(destination.id) }
                    } + [{ try launchJobs.setOpensAtLogin(false) }])
            }
        }
    }

    /// See ``Backend/turnOn()``.
    public func turnOn() async throws {
        try await onOwnThread { _ in
            try SavedSettings.changing.withLock { _ in
                guard var settings = try saved.current() else { throw NotSetUp() }
                // First, so that the app opens and does the rest if this is cut short after the next line.
                let login = Result {
                    try launchJobs.setOpensAtLogin(settings.opensAtLogin ?? true)
                }
                settings.isTurnedOff = nil
                try saved.save(settings)
                try Self.each(
                    settings.destinations.map { destination in
                        { try live(destination.id).startBackup() }
                    } + [login.get])
            }
        }
    }

    /// Tries all of them, whatever goes wrong with the others. Then throws the first problem.
    private static func each(_ steps: [() throws -> Void]) throws {
        for result in steps.map({ step in Result { try step() } }) { try result.get() }
    }

    /// See ``Backend/repairSharedParts()``.
    public func repairSharedParts() async throws {
        try await onOwnThread { _ in
            try SavedSettings.changing.withLock { _ in try repairSharedPartsNow() }
        }
    }

    private func repairSharedPartsNow() throws {
        let settings: BackupSettings?
        do {
            settings = try saved.current()
        } catch let damage as DamagedSettings {
            // Those of older versions could only fail now. The others may be needed again.
            try launchJobs.removeOthers(than: nil)
            throw damage
        }
        let listed = settings?.destinations.map(\.id) ?? []
        try Self.each([
            {
                try launchJobs.removeOthers(than: listed)
                if settings != nil { try removeLeftovers(except: listed) }
            },
            {
                guard let settings else { return }
                try launchJobs.setOpensAtLogin(
                    settings.isTurnedOff != true && settings.opensAtLogin ?? true)
            },
        ])
    }

    /// What removing a destination has left behind if it was cut short: its login and its folder.
    private func removeLeftovers(except listed: [UUID]) throws {
        for id in try saved.folders() where !listed.contains(id) {
            if try !BackupLock.isHeld(in: saved.store(of: id)) { try forget(id) }
        }
    }

    /// Only for a destination that is off the list. The folder last, because it is all that tells the next try.
    private func forget(_ id: UUID) throws {
        let secrets = secrets.entries(of: id)
        for name in [SecretName.s3KeyID, SecretName.s3Secret] { try secrets.remove(name) }
        try saved.removeFolder(of: id)
    }

    /// See ``Backend/remove(_:)``.
    public func remove(_ id: UUID) async throws {
        try await onOwnThread { _ in
            try SavedSettings.changing.withLock { _ in
                guard var settings = try saved.current(), settings[id: id] != nil else { return }
                // First, or its job could still run after nothing mentions it any more. If this is cut short here, the
                // destination is still in the list, and the hourly repair turns the job on again.
                try launchJobs.remove(id)
                try BackupLock.run(in: saved.createStore(of: id)) {
                    settings.remove(id)
                    try saved.save(settings)
                }
                // It is gone. If this fails, the hourly repair tries it again.
                try? forget(id)
            }
        }
    }

    // MARK: - A new destination

    /// See ``Backend/sshKeys(host:port:)``.
    public func sshKeys(host: String, port: Int) async throws -> SSHKeys {
        try await setup.sshKeys(host: host, port: port)
    }

    /// See ``Backend/prepare(_:)``.
    public func prepare(_ destination: NewDestination) async throws {
        // Now, and not only when everything else is done.
        try launchJobs.checkProgram()
        try await setup.prepare(destination)
    }

    /// See ``Backend/askForFolders(_:)``.
    public func askForFolders(_ scope: Selection.Scope) async throws -> [FolderAccess] {
        try await setup.askForFolders(scope)
    }

    /// See ``Backend/filesSize(_:)``.
    public func filesSize(_ selection: Selection) async throws -> FilesSize {
        try await setup.filesSize(selection)
    }

    /// See ``Backend/roomOnDisk()``.
    public func roomOnDisk() async throws -> Int64? { try await setup.roomOnDisk() }

    /// See ``Backend/newRecoverySheet()``.
    public func newRecoverySheet() async throws -> RecoverySheet {
        try await setup.newRecoverySheet()
    }

    /// See ``Backend/finishSetup(keyGroups:selection:sizeLimit:)``.
    @discardableResult
    public func finishSetup(
        keyGroups: [Int: String], selection: Selection, sizeLimit: Int64?
    ) async throws -> UUID {
        let id = try await setup.finishSetup(
            keyGroups: keyGroups, selection: selection, sizeLimit: sizeLimit)
        beginYear()
        try await onOwnThread { _ in
            do {
                try SavedSettings.changing.withLock { _ in
                    // It can have been removed again by now.
                    guard try saved.current()?[id: id] != nil else { return }
                    // If this fails, the backups can start all the same. The hourly repair tries it again and says why.
                    _ = try? repairSharedPartsNow()
                    // Also starts the first backup, because one is due.
                    try launchJobs.install(id)
                }
            } catch {
                let why = Explanation(error)
                throw HourlyBackupsOff(reason: why.words, details: why.details, destination: id)
            }
        }
        return id
    }

    // MARK: - The yearly question

    /// See ``Backend/sheetReminder()``.
    public func sheetReminder() async throws -> SheetReminder? {
        try root.read(SheetReminder.self, from: FileName.sheetReminder)
    }

    /// See ``Backend/save(_:)``.
    public func save(_ reminder: SheetReminder) async throws {
        try root.write(reminder, to: FileName.sheetReminder)
    }

    /// If it cannot be saved, the question only comes too early. That must not get in the way of the sheet.
    ///
    /// With several destinations, the question is about all sheets, so having seen one is no answer.
    func beginYear() {
        guard (try? saved.current())?.destinations.count == 1 else { return }
        try? root.write(SheetReminder(seen: .now), to: FileName.sheetReminder)
    }

    /// See ``Backend/removeOldVolumes()``.
    public func removeOldVolumes() async {
        // Nothing depends on it, and the next volume and the next start try it again.
        try? await onOwnThread { _ in try BackupVolume.removeLeftovers(in: volumes) }
    }

    /// See ``Backend/openExisting(_:key:)``.
    public func openExisting(
        _ place: NewDestination, key: RecoveryKey
    ) async throws -> any StoredBackups {
        try await setup.openExisting(place, key: key)
    }
}
