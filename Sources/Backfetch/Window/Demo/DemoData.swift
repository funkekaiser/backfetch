#if DEBUG
    import BackfetchCore
    import Foundation

    /// The situations that demo mode can show: `--demo incomplete`.
    enum DemoScene: String, CaseIterable {
        case notSetUp = "new"
        case firstBackup = "first"
        case complete
        case running
        case checking
        case incomplete
        case failed
        case diskMissing = "disk-missing"
        case damaged
        case unreadable
        case damagedSettings = "damaged-settings"
        case backupsOff = "backups-off"
        case turnedOff = "turned-off"
        case sheetReminder = "sheet-reminder"
        case twoPlaces = "two-places"
        /// The first backup to the second place, which can take days.
        case twoPlacesFirst = "two-places-first"
        case twoPlacesFailed = "two-places-failed"

        /// The same for the second place.
        var inSecondPlace: DemoScene {
            switch self {
            case .twoPlaces: .complete
            case .twoPlacesFirst: .firstBackup
            case .twoPlacesFailed: .incomplete
            default: .notSetUp
            }
        }
    }

    /// Everything that demo mode makes up.
    enum DemoData {
        static let home = "/Users/anna"
        static let volume = UUID()
        static let folder = "/Volumes/Backup Disk/Backfetch"
        static let publicKey =
            "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDemoDemoDemoDemoDemoDemoDemoDemoDemoDemo0 backfetch"

        private struct NoKey: Error {}

        static func hostKey() throws -> SSHHostKey {
            let type = "ssh-ed25519"
            // The key repeats its type: four bytes of length, then the name.
            var data = Data([0, 0, 0, UInt8(type.utf8.count)])
            data.append(Data(type.utf8))
            data.append(Data(repeating: 7, count: 36))
            guard let key = SSHHostKey(rawValue: "\(type) \(data.base64EncodedString())") else {
                throw NoKey()
            }
            return key
        }

        static func destination() throws -> Destination {
            .folder(try .init(volume: volume, path: "Backfetch"))
        }

        static func configuration() throws -> Configuration {
            var selection = Selection()
            for name in ["Downloads", "Movies/Raw footage"] {
                try selection.leaveOut("\(home)/\(name)", home: home)
            }
            var configuration = Configuration(
                destination: try destination(), repositoryID: "demo", host: "demo",
                selection: selection)
            configuration.placeName = "Backup Disk"
            return configuration
        }

        static func onServer(sizeLimit: Int64?) throws -> Configuration {
            var configuration = try configuration()
            configuration.destination = .sftp(
                try .init(
                    user: "anna", host: "backup.example.com", port: 22, path: "backups/mac",
                    hostKey: hostKey()))
            configuration.sizeLimit = sizeLimit
            configuration.placeName = nil
            return configuration
        }

        // MARK: Status

        static let filesSize: Int64 = 96_400_000_000

        static func progress(_ done: Double) -> BackupProgress {
            let files = 48_210
            let bytes = Double(filesSize)
            // The counters can only be made from what restic writes.
            let json = """
                {"filesDone": \(Int(Double(files) * done)), "totalFiles": \(files), \
                "bytesDone": \(Int64(bytes * done)), "totalBytes": \(Int64(bytes)), "currentFiles": []}
                """
            return BackupProgress(
                phase: .backingUp,
                counters: try? JSONDecoder().decode(
                    BackupMessage.Progress.self, from: Data(json.utf8)))
        }

        static let missed = [
            MissedItem(
                path: "\(home)/Library/Mobile Documents/com~apple~CloudDocs/Holiday film.mov",
                reason:
                    "It is only in iCloud and has to be downloaded for the backup, which needs 48 GB of space. This Mac has 31 GB free, and the backup may use 25 GB of that. Free up some space."
            ),
            MissedItem(
                path: "\(home)/Music/Music",
                reason:
                    "openfile for readdirnames failed: open \(home)/Music/Music: operation not permitted"
            ),
            FragileFile.inUse("\(home)/Virtual Machines/Linux.img"),
        ]

        static func situation(_ scene: DemoScene, now: Date) throws -> Situation {
            switch scene {
            case .notSetUp: return .notSetUp
            case .unreadable:
                throw UnreadableStatus(reason: "cannot read status.json: the data is corrupted")
            case .damagedSettings: throw DamagedSettings()
            case .firstBackup, .running:
                return .running(progress(0.42), before(scene, now: now))
            case .turnedOff: return .turnedOff(before(scene, now: now))
            case .checking: return .running(.init(phase: .checking), before(scene, now: now))
            case .complete, .incomplete, .failed, .diskMissing, .damaged, .backupsOff,
                .sheetReminder, .twoPlaces, .twoPlacesFirst, .twoPlacesFailed:
                return .idle(before(scene, now: now))
            }
        }

        /// The status that is known in this scene.
        static func before(_ scene: DemoScene, now: Date) -> Status {
            var status = Status()
            func record(_ hoursAgo: Double, _ outcome: Status.Outcome) {
                let start = now - hoursAgo * 3600
                status.record(.init(start: start, end: start + 300, outcome: outcome))
            }
            if scene == .firstBackup || scene == .notSetUp { return status }
            record(scene == .diskMissing ? 26 : 2, .complete(vanished: []))
            switch scene {
            case .incomplete: record(0.4, .incomplete(missed: missed))
            case .failed:
                record(
                    0.4,
                    .failed(
                        reason:
                            "macOS asked whether Backfetch may open “Documents”, and nobody answered."
                    ))
            case .diskMissing: record(0.4, .waitingForDisk)
            case .damaged:
                status.damage = "pack df8db4c5: does not exist"
                record(0.4, .incomplete(missed: Array(missed.prefix(1))))
            case .notSetUp, .firstBackup, .complete, .running, .checking, .unreadable,
                .damagedSettings, .backupsOff, .turnedOff, .sheetReminder, .twoPlaces,
                .twoPlacesFirst, .twoPlacesFailed:
                break
            }
            return status
        }

        static let access = [
            FolderAccess(path: "\(home)/Desktop", answer: .allowed),
            FolderAccess(path: "\(home)/Documents", answer: .allowed),
            FolderAccess(path: "\(home)/Music", answer: .refused),
            FolderAccess(path: "\(home)/Downloads", answer: .unanswered),
        ]

        // MARK: Restoring

        /// The newest backup does not have it any more.
        static let deletedFolder = "\(home)/Documents/Taxes 2024"

        static func snapshots(now: Date) -> [Snapshot] {
            (0..<14).map { index in
                let isComplete = index != 1 && index != 6
                return Snapshot(
                    id: "demo-\(index)",
                    time: now - Double(index < 5 ? index : index * 24 - 100) * 3600,
                    host: "demo", paths: [home],
                    tags: ["backfetch", isComplete ? "complete" : "incomplete"])
            }
        }

        static func files(in folder: String, now: Date) -> [BackedUpItem] {
            let names: [(String, Int64?)] =
                switch folder {
                case home:
                    [
                        ("Desktop", nil), ("Documents", nil), ("Library", nil), ("Music", nil),
                        ("Pictures", nil), ("Projects", nil), ("Shopping list.txt", 1_240),
                    ]
                case "\(home)/Documents":
                    [
                        ("Letters", nil), ("Taxes", nil), ("Contract.pdf", 482_000),
                        ("Garden plan.pages", 2_310_000), ("Recipes.docx", 96_500),
                    ]
                case "\(home)/Library": [("Mobile Documents", nil)]
                case "\(home)/Library/Mobile Documents":
                    [("com~apple~CloudDocs", nil), ("iCloud~md~obsidian", nil)]
                default: [("Notes.txt", 3_400), ("Photo.heic", 2_900_000)]
                }
            return names.enumerated().map { index, item in
                BackedUpItem(
                    path: "\(folder)/\(item.0)", kind: item.1 == nil ? .folder : .file,
                    size: item.1,
                    modified: now - Double(index * 5 + 1) * 86_400)
            }
        }

        /// Of the made-up backups, the second is incomplete.
        static func versions(of path: String, in snapshots: [Snapshot]) -> FileVersions {
            let found = [(0, 482_000), (1, 479_500), (5, 466_200), (6, 466_100), (11, 120_800)]
            return FileVersions(
                versions: found.compactMap { index, size in
                    guard snapshots.indices.contains(index) else { return nil }
                    let snapshot = snapshots[index]
                    // Large enough to be named as possibly unusable.
                    let isImage = path.hasSuffix(".img")
                    return FileVersion(
                        file: .init(
                            path: path, kind: .file, size: Int64(size) * (isImage ? 20_000 : 1),
                            modified: snapshot.time - Double(index * 7_000 + 1_900)),
                        snapshot: snapshot)
                }, unsearched: 0)
        }

        static func restoreProgress(_ done: Double) -> RestoreProgress {
            RestoreProgress(
                filesDone: Int(412 * done), totalFiles: 412, bytesDone: Int64(1_830_000_000 * done),
                totalBytes: 1_830_000_000)
        }
    }
#endif
