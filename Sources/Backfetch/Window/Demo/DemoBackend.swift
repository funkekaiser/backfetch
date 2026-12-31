#if DEBUG
    import BackfetchCore
    import BackfetchEngine
    import Foundation

    /// Made-up data for demo mode and the pictures. Touches no folder, no Keychain and no launchd.
    actor DemoBackend: Backend {
        private let scene: DemoScene
        private var saved: BackupSettings?
        private var parts: [UUID: DemoPart] = [:]
        /// The backups that were asked for, in this order. The first one runs, the others wait.
        private var queue: [UUID] = []
        /// When the first one of them began.
        private var start: Date?
        private var isDamaged: Bool
        /// What setup has prepared.
        private var prepared: SavedDestination?
        private var reminder: SheetReminder?
        private let key = RecoveryKey.random()
        private let clock: @Sendable () -> Date
        /// Whether a program uses the backups that are shown in Finder.
        private var areVolumesInUse = false
        func set(areVolumesInUse: Bool) { self.areVolumesInUse = areVolumesInUse }
        private var ejectDelay = Duration.zero
        func set(ejectDelay: Duration) { self.ejectDelay = ejectDelay }
        /// How long the slow calls take.
        let delay: Duration
        /// What macOS says about the folders.
        private let access: [FolderAccess]
        /// How long it takes to ask about them, if not as long as everything else.
        private let answerDelay: Duration?

        /// How much fits on the disk.
        private let room: Int64
        private let canMeasureAll: Bool
        private let hasLongNames: Bool
        /// How long it takes to add up the files, if not as long as everything else.
        private let measuringDelay: Duration?

        /// - Parameter destinations: others than those of the scene, each with nothing wrong.
        init(
            scene: DemoScene, destinations: [SavedDestination]? = nil,
            delay: Duration = .seconds(1), access: [FolderAccess] = DemoData.access,
            answerDelay: Duration? = nil, room: Int64 = 980_000_000_000,
            canMeasureAll: Bool = true, hasLongNames: Bool = false, measuringDelay: Duration? = nil,
            clock: @escaping @Sendable () -> Date = { Date() }
        ) throws {
            self.scene = scene
            self.delay = delay
            self.access = access
            self.answerDelay = answerDelay
            self.clock = clock
            self.room = room
            self.canMeasureAll = canMeasureAll
            self.hasLongNames = hasLongNames
            self.measuringDelay = measuringDelay
            isDamaged = scene == .damagedSettings
            if scene == .notSetUp || scene == .damagedSettings { return }
            var settings = BackupSettings(host: "demo", selection: try DemoData.selection())
            if scene.isTurnedOff { settings.isTurnedOff = true }
            var states = scene.parts
            for entry in try destinations ?? DemoData.destinations(states.count) {
                parts[entry.id] = states.isEmpty ? .complete : states.removeFirst()
                settings.add(entry)
            }
            saved = settings
        }

        // MARK: Backups

        private static let length: TimeInterval = 40

        func situation(of id: UUID) throws -> Situation {
            guard let part = parts[id] else { return .notSetUp }
            let now = clock()
            if saved?.isTurnedOff == true { return .turnedOff(DemoData.before(part, now: now)) }
            while let start, let first = queue.first,
                now.timeIntervalSince(start) >= Self.length
            {
                parts[first] = .complete
                queue.removeFirst()
                self.start = queue.isEmpty ? nil : start + Self.length
            }
            guard queue.contains(id) else { return try DemoData.situation(part, now: now) }
            let before = DemoData.before(part, now: now)
            guard queue.first == id, let start else {
                return .running(.init(phase: .waiting), before)
            }
            let done = now.timeIntervalSince(start) / Self.length
            return .running(
                done < 0.9 ? DemoData.progress(done / 0.9) : .init(phase: .checking), before)
        }

        func backUp(to id: UUID) {
            guard !queue.contains(id) else { return }
            if queue.isEmpty { start = clock() }
            queue.append(id)
        }

        func stop(_ id: UUID) {
            if queue.first == id { start = clock() }
            queue.removeAll { $0 == id }
            if queue.isEmpty { start = nil }
            if parts[id] == .firstWaiting { parts[id] = .noBackup }
            if [.running, .waiting, .checking].contains(parts[id]) { parts[id] = .complete }
        }

        func repairSharedParts() throws {
            if scene == .backupsOff { throw LaunchProblem.notTurnedOn(5) }
        }

        func turnOff() async throws {
            if !queue.isEmpty { try await Task.sleep(for: delay) }
            queue = []
            start = nil
            saved?.isTurnedOff = true
        }

        func turnOn() {
            saved?.isTurnedOff = nil
            for destination in saved?.destinations ?? [] { backUp(to: destination.id) }
        }

        // MARK: Setup

        func sshKeys(host: String, port: Int) async throws -> SSHKeys {
            try await Task.sleep(for: delay)
            try Destination.SFTP.check(host: host, port: port)
            return SSHKeys(
                ours: DemoData.publicKey,
                server: try DemoData.hostKey(host == DemoData.otherServer ? 8 : 7))
        }

        func sshKey() -> String { DemoData.publicKey }

        func prepare(_ destination: NewDestination) async throws {
            try await Task.sleep(for: delay)
            prepared =
                switch destination {
                case .folder(let url): try DemoData.disk(path: url.lastPathComponent)
                case .sftp(let server):
                    .init(destination: .sftp(server), repositoryID: "demo")
                case .s3(let storage, _): .init(destination: .s3(storage), repositoryID: "demo")
                }
        }

        func unfinishedChoice() -> Selection? { nil }

        func saveUnfinishedChoice(_ selection: Selection) {}

        func askForFolders(_ parts: Set<Selection.Part>) async throws -> [FolderAccess] {
            try await Task.sleep(for: answerDelay ?? delay)
            return access
        }

        func filesSize(_ selection: Selection) async throws -> FilesSize {
            try await Task.sleep(for: measuringDelay ?? delay)
            return DemoData.measured(
                selection, isComplete: canMeasureAll, hasLongNames: hasLongNames)
        }

        func roomOnDisk() -> Int64? { room }

        func newRecoverySheet() -> RecoverySheet {
            RecoverySheet(folder: DemoData.folder, key: key)
        }

        func recoverySheet() -> RecoverySheet {
            reminder = SheetReminder(seen: clock())
            return newRecoverySheet()
        }

        func sheetReminder() -> SheetReminder? {
            reminder ?? (scene == .sheetReminder ? SheetReminder(seen: .distantPast) : nil)
        }

        func save(_ reminder: SheetReminder) { self.reminder = reminder }

        func finishSetup(
            keyGroups: [Int: String], selection: Selection, sizeLimit: Int64?
        ) async throws -> UUID {
            try key.confirm(keyGroups)
            var new = try prepared ?? DemoData.disk()
            if !new.destination.isDisk { new.sizeLimit = sizeLimit }
            var settings = saved ?? BackupSettings(host: "demo", selection: selection)
            settings.add(new)
            saved = settings
            isDamaged = false
            parts[new.id] = .firstBackup
            if scene == .backupsOff {
                throw HourlyBackupsOff(
                    reason: "\(LaunchProblem.notTurnedOn(5))", destination: new.id)
            }
            backUp(to: new.id)
            return new.id
        }

        // MARK: Settings

        func settings() throws -> BackupSettings? {
            if isDamaged { throw DamagedSettings() }
            return saved
        }

        func destination(_ id: UUID) -> any DestinationBackend {
            DemoDestination(
                id: id, backend: self,
                backups: DemoBackups(part: parts[id], delay: delay, clock: clock))
        }

        func change(_ selection: Selection) { saved?.selection = selection }

        fileprivate func move(_ id: UUID, to destination: Destination) {
            saved?.changeLogin(of: id, to: destination, isInSecondPlace: false)
        }

        func setSizeLimit(_ bytes: Int64, of id: UUID) { saved?.setSizeLimit(bytes, of: id) }

        func setOpensAtLogin(_ isOn: Bool) { saved?.opensAtLogin = isOn }

        func remove(_ id: UUID) async throws {
            try await Task.sleep(for: delay)
            stop(id)
            saved?.remove(id)
            parts[id] = nil
        }

        /// Nothing opens it.
        func logFile() -> URL { URL(filePath: "\(DemoData.home)/log.txt") }

        func removeOldVolumes() {}

        fileprivate func eject() async throws {
            try await Task.sleep(for: ejectDelay)
            if areVolumesInUse {
                throw BackupsInUse(volume: "Backups on Backup Disk", program: "Preview")
            }
        }

        func openExisting(
            _ place: NewDestination, key: RecoveryKey
        ) async throws -> any StoredBackups {
            try await Task.sleep(for: delay)
            return DemoBackups(delay: delay, clock: clock)
        }
    }

    /// One destination of a ``DemoBackend``.
    struct DemoDestination: DestinationBackend {
        let id: UUID
        let backend: DemoBackend
        let backups: DemoBackups

        func situation() async throws -> Situation { try await backend.situation(of: id) }
        func backUpNow() async { await backend.backUp(to: id) }
        func stop() async { await backend.stop(id) }
        func repairBackgroundJob() {}
        func setSizeLimit(_ bytes: Int64) async { await backend.setSizeLimit(bytes, of: id) }
        func recoverySheet() async -> RecoverySheet { await backend.recoverySheet() }
        func enterKeyAgain(_ key: RecoveryKey) async throws {
            try await Task.sleep(for: backend.delay)
        }
        func changeLogin(to login: NewLogin, key: RecoveryKey?) async throws {
            try await Task.sleep(for: backend.delay)
            if case .sftp(let server) = login { await backend.move(id, to: .sftp(server)) }
        }

        func mountBackups() async throws -> any MountedBackups {
            try await Task.sleep(for: backend.delay)
            if backups.part == .diskMissing { throw DestinationNotConnected() }
            return DemoVolume(backend: backend, areSomeDamaged: backups.part == .damaged)
        }

        func snapshots() async throws -> [Snapshot] { try await backups.snapshots() }
        func files(in snapshotID: String, folder: String) async throws -> [BackedUpItem] {
            try await backups.files(in: snapshotID, folder: folder)
        }
        func versions(
            of path: String, in snapshots: [Snapshot],
            onProgress: @escaping @Sendable (SearchProgress) -> Void
        ) async throws -> FileVersions {
            try await backups.versions(of: path, in: snapshots, onProgress: onProgress)
        }
        func restore(
            _ paths: [String], from snapshotID: String, into folder: URL,
            onProgress: @escaping @Sendable (RestoreProgress) -> Void
        ) async throws -> RestoreResult {
            try await backups.restore(
                paths, from: snapshotID, into: folder, onProgress: onProgress)
        }
    }

    /// Nothing is really there.
    final class DemoVolume: MountedBackups {
        let folder: URL? = URL(filePath: "/Volumes/Backups on Backup Disk")
        let areSomeDamaged: Bool
        private let backend: DemoBackend
        init(backend: DemoBackend, areSomeDamaged: Bool) {
            self.backend = backend
            self.areSomeDamaged = areSomeDamaged
        }
        func eject() async throws { try await backend.eject() }
        func stop() {}
    }

    /// Made-up backups to restore from.
    struct DemoBackups: StoredBackups {
        var part: DemoPart?
        /// How every restore ends.
        var restored = RestoreResult.complete
        var delay = Duration.seconds(1)
        var clock: @Sendable () -> Date = { Date() }

        func snapshots() async throws -> [Snapshot] {
            if part == .diskMissing { throw DestinationNotConnected() }
            let snapshots = DemoData.snapshots(now: clock())
            if part == .damaged { throw UnreadableBackups(others: snapshots) }
            return snapshots
        }

        func files(in snapshotID: String, folder: String) async throws -> [BackedUpItem] {
            if folder == DemoData.deletedFolder, snapshotID == "demo-0" {
                throw RestoreError.notInSnapshot([folder])
            }
            return DemoData.files(in: folder, now: clock())
        }

        func versions(
            of path: String, in snapshots: [Snapshot],
            onProgress: @escaping @Sendable (SearchProgress) -> Void
        ) async throws -> FileVersions {
            for done in stride(from: 0, through: snapshots.count, by: 4) {
                onProgress(SearchProgress(done: done, total: snapshots.count))
                try await Task.sleep(for: delay)
            }
            return DemoData.versions(of: path, in: snapshots)
        }

        func restore(
            _ paths: [String], from snapshotID: String, into folder: URL,
            onProgress: @escaping @Sendable (RestoreProgress) -> Void
        ) async throws -> RestoreResult {
            for step in 0...8 {
                onProgress(DemoData.restoreProgress(Double(step) / 8))
                try await Task.sleep(for: delay)
            }
            return restored
        }
    }
#endif
