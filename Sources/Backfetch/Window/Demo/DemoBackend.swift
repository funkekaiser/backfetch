#if DEBUG
    import BackfetchCore
    import BackfetchEngine
    import Foundation

    /// Made-up data for demo mode and the pictures. Touches no folder, no Keychain and no launchd.
    actor DemoBackend: Backend {
        private var scene: DemoScene
        /// When the made-up backup began, if one runs by itself.
        private var start: Date?
        private var configuration: Configuration?
        private var destination: Destination?
        private var reminder: SheetReminder?
        private let key = RecoveryKey.random()
        private let clock: @Sendable () -> Date
        /// How long the slow calls take.
        private let delay: Duration
        /// What macOS says about the folders.
        private let access: [FolderAccess]
        /// How long it takes to ask about them, if not as long as everything else.
        private let answerDelay: Duration?
        /// Only for the second place: the first one, for what both share.
        private let first: DemoBackend?
        private var wasTurnedOff = false

        init(
            scene: DemoScene, configuration: Configuration? = nil, delay: Duration = .seconds(1),
            access: [FolderAccess] = DemoData.access, answerDelay: Duration? = nil,
            first: DemoBackend? = nil, clock: @escaping @Sendable () -> Date = { Date() }
        ) {
            self.first = first
            self.delay = delay
            self.access = access
            self.answerDelay = answerDelay
            self.scene = scene
            self.configuration = configuration
            self.clock = clock
        }

        // MARK: Backups

        private static let length: TimeInterval = 40

        private var isTurnedOff: Bool { scene == .turnedOff }

        func situation() async throws -> Situation {
            let now = clock()
            if let first, scene != .notSetUp {
                if await first.isTurnedOff {
                    wasTurnedOff = true
                    start = nil
                    return .turnedOff(DemoData.before(.complete, now: now))
                }
                if wasTurnedOff {
                    wasTurnedOff = false
                    start = now
                }
            }
            if let start {
                let done = now.timeIntervalSince(start) / Self.length
                if done < 0.9 {
                    return .running(DemoData.progress(done / 0.9), DemoData.before(scene, now: now))
                }
                if done < 1 {
                    return .running(.init(phase: .checking), DemoData.before(scene, now: now))
                }
                self.start = nil
                scene = .complete
            }
            _ = try settings()
            return try DemoData.situation(scene, now: now)
        }

        func backUpNow() { if start == nil { start = clock() } }

        func stop() {
            start = nil
            if scene == .running || scene == .checking { scene = .complete }
        }

        func repairBackgroundJob() throws {
            if scene == .backupsOff { throw LaunchProblem.notTurnedOn(5) }
        }

        func turnOff() async throws {
            if start != nil { try await Task.sleep(for: delay) }
            start = nil
            scene = .turnedOff
        }

        func turnOn() {
            scene = .complete
            start = clock()
        }

        // MARK: Setup

        func sshKeys(host: String, port: Int) async throws -> SSHKeys {
            try await Task.sleep(for: delay)
            return SSHKeys(ours: DemoData.publicKey, server: try DemoData.hostKey())
        }

        func prepare(_ destination: NewDestination) async throws {
            try await Task.sleep(for: delay)
            self.destination =
                switch destination {
                case .folder(let url):
                    .folder(try .init(volume: DemoData.volume, path: url.lastPathComponent))
                case .sftp(let server): .sftp(server)
                case .s3(let storage, _): .s3(storage)
                }
        }

        func askForFolders(_ scope: Selection.Scope) async throws -> [FolderAccess] {
            try await Task.sleep(for: answerDelay ?? delay)
            return access
        }

        func filesSize(_ selection: Selection) async throws -> Int64 {
            try await Task.sleep(for: delay)
            return DemoData.filesSize
        }

        func recoverySheet(forSetup: Bool) -> RecoverySheet {
            if !forSetup { reminder = SheetReminder(seen: clock()) }
            return RecoverySheet(folder: DemoData.folder, key: key)
        }

        func sheetReminder() -> SheetReminder? {
            reminder ?? (scene == .sheetReminder ? SheetReminder(seen: .distantPast) : nil)
        }

        func save(_ reminder: SheetReminder) { self.reminder = reminder }

        func finishSetup(
            keyGroups: [Int: String], selection: Selection, sizeLimit: Int64?
        ) async throws {
            try key.confirm(keyGroups)
            configuration = Configuration(
                destination: try destination ?? DemoData.destination(),
                repositoryID: "demo", host: "demo", selection: selection)
            configuration?.sizeLimit = sizeLimit
            if scene == .backupsOff {
                throw HourlyBackupsOff(reason: "\(LaunchProblem.notTurnedOn(5))")
            }
            scene = .firstBackup
            start = clock()
        }

        func enterKeysAgain(_ key: RecoveryKey, s3Keys: S3Keys?) async throws {
            try await Task.sleep(for: delay)
        }

        // MARK: Settings

        func settings() throws -> Configuration? {
            if scene == .notSetUp { return nil }
            if scene == .damagedSettings {
                throw DamagedSettings(place: first == nil ? .first : .second)
            }
            if configuration == nil { configuration = try DemoData.configuration() }
            return configuration
        }

        func change(_ selection: Selection) throws {
            _ = try settings()
            configuration?.selection = selection
        }

        func setSizeLimit(_ bytes: Int64) throws {
            _ = try settings()
            configuration?.sizeLimit = bytes
        }

        func setOpensAtLogin(_ isOn: Bool) throws {
            _ = try settings()
            configuration?.opensAtLogin = isOn
        }

        func removeSecondPlace() async throws {
            try await Task.sleep(for: delay)
            start = nil
            configuration = nil
            scene = .notSetUp
        }

        // MARK: Restoring

        func openExisting(
            _ place: NewDestination, key: RecoveryKey
        ) async throws -> any StoredBackups {
            try await Task.sleep(for: delay)
            return DemoBackend(scene: .complete, delay: delay, clock: clock)
        }

        func snapshots() throws -> [Snapshot] {
            if scene == .diskMissing { throw DestinationNotConnected() }
            let snapshots = DemoData.snapshots(now: clock())
            if scene == .damaged { throw UnreadableBackups(others: snapshots) }
            return snapshots
        }

        func files(in snapshotID: String, folder: String) throws -> [BackedUpItem] {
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
            return .complete
        }
    }
#endif
