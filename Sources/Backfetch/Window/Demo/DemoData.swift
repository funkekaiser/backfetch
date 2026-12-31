#if DEBUG
    import BackfetchCore
    import BackfetchEngine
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
        /// Backups go on, but old ones cannot be removed.
        case fullDisk = "full-disk"
        case diskMissing = "disk-missing"
        case hotspot
        /// Something was wrong before.
        case hotspotFailed = "hotspot-failed"
        case damaged
        case unreadable
        case damagedSettings = "damaged-settings"
        case backupsOff = "backups-off"
        case turnedOff = "turned-off"
        case sheetReminder = "sheet-reminder"
        /// All have been removed.
        case empty
        case two
        case twoHotspot = "two-hotspot"
        /// The first backup to the second one, which can take days.
        case twoFirst = "two-first"
        /// A first backup that waits for its turn, and one that has done so for days.
        case threeWaiting = "three-waiting"
        case threeOverdue = "three-overdue"
        case five
        case fiveRunning = "five-running"
        case fiveProblem = "five-problem"
        case fiveProblems = "five-problems"
        case fiveTurnedOff = "five-turned-off"

        /// What each of the destinations shows.
        var parts: [DemoPart] {
            switch self {
            case .notSetUp, .damagedSettings, .empty: []
            case .firstBackup: [.firstBackup]
            case .running: [.running]
            case .checking: [.checking]
            case .incomplete: [.incomplete]
            case .failed: [.failed]
            case .fullDisk: [.fullDisk]
            case .diskMissing: [.diskMissing]
            case .hotspot: [.waitingForWiFi]
            case .hotspotFailed: [.failedBeforeWiFi]
            case .damaged: [.damaged]
            case .unreadable: [.unreadable]
            case .complete, .backupsOff, .turnedOff, .sheetReminder: [.complete]
            case .two: [.complete, .complete]
            case .twoHotspot: [.complete, .waitingForWiFi]
            case .twoFirst: [.complete, .firstBackup]
            case .threeWaiting: [.complete, .running, .firstWaiting]
            case .threeOverdue: [.complete, .running, .firstOverdue]
            case .five, .fiveTurnedOff: Array(repeating: .complete, count: 5)
            case .fiveRunning: [.complete, .running, .waiting, .diskMissing, .complete]
            case .fiveProblem: [.complete, .complete, .incomplete, .complete, .complete]
            case .fiveProblems: [.failed, .running, .incomplete, .damaged, .unreadable]
            }
        }

        var isTurnedOff: Bool { self == .turnedOff || self == .fiveTurnedOff }
    }

    /// What one destination can show.
    enum DemoPart {
        case firstBackup, complete, running, waiting, checking, incomplete, failed, diskMissing
        case fullDisk, waitingForWiFi, failedBeforeWiFi
        case damaged, unreadable, firstWaiting, firstOverdue, noBackup
    }

    /// Everything that demo mode makes up.
    enum DemoData {
        static let home = "/Users/anna"
        static let volume = UUID()
        static let folder = "/Volumes/Backup Disk/Backfetch"
        static let publicKey =
            "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIDemoDemoDemoDemoDemoDemoDemoDemoDemoDemo0 backfetch"

        private struct NoKey: Error {}

        /// A server with another host key than the one in ``server(sizeLimit:)``.
        static let otherServer = "nas.example.com"

        static func hostKey(_ byte: UInt8 = 7) throws -> SSHHostKey {
            let type = "ssh-ed25519"
            // The key repeats its type: four bytes of length, then the name.
            var data = Data([0, 0, 0, UInt8(type.utf8.count)])
            data.append(Data(type.utf8))
            data.append(Data(repeating: byte, count: 36))
            guard let key = SSHHostKey(rawValue: "\(type) \(data.base64EncodedString())") else {
                throw NoKey()
            }
            return key
        }

        static func disk(path: String = "Backfetch") throws -> SavedDestination {
            SavedDestination(
                destination: .folder(try .init(volume: volume, path: path)),
                repositoryID: "demo", diskName: "Backup Disk")
        }

        static func server(sizeLimit: Int64? = 200_000_000_000) throws -> SavedDestination {
            SavedDestination(
                destination: .sftp(
                    try .init(
                        user: "anna", host: "backup.example.com", port: 22, path: "backups/mac",
                        hostKey: hostKey())), repositoryID: "demo", sizeLimit: sizeLimit)
        }

        static func cloud() throws -> SavedDestination {
            SavedDestination(
                destination: .s3(
                    try .init(
                        endpoint: "https://s3.eu-central-1.example.com", bucket: "anna-backup",
                        prefix: "a/rather/long/path/to/the/backups/of/this/mac",
                        region: "eu-central-1")), repositoryID: "demo",
                sizeLimit: 500_000_000_000)
        }

        /// Up to five.
        static func destinations(_ count: Int) throws -> [SavedDestination] {
            let all = [
                try disk(), try server(), try cloud(),
                SavedDestination(
                    destination: .folder(try .init(volume: UUID(), path: "Backfetch")),
                    repositoryID: "demo", diskName: "T7"),
                SavedDestination(
                    destination: .folder(try .init(volume: UUID(), path: "Backfetch")),
                    repositoryID: "demo",
                    diskName: "The large old disk from the office with a long name"),
            ]
            return Array(all.prefix(count))
        }

        static func selection() throws -> Selection {
            var selection = Selection()
            for name in ["Downloads", "Movies/Raw footage"] {
                try selection.leaveOut("\(home)/\(name)", home: home)
            }
            return selection
        }

        // MARK: Status

        static let filesSize: Int64 = 96_400_000_000

        private static let longName = "Photos and films from the old computer, please do not delete"

        /// - Parameter isComplete: whether everything could be measured.
        static func measured(
            _ selection: Selection, isComplete: Bool = true, hasLongNames: Bool = false
        ) -> FilesSize {
            let all = FilesSize(
                selection: Selection(parts: selection.parts), bytes: filesSize,
                folders: [
                    (hasLongNames ? longName : "Movies", 41_300),
                    ("Library/Mobile Documents/com~apple~CloudDocs/Film", 22_800),
                    (
                        "Library/Mobile Documents/F3LWYJ7GM7~com~apple~mobilegarageband",
                        hasLongNames ? 20_000 : 0
                    ),
                    ("Pictures", 17_900), ("Documents", 6_200), ("Downloads", 3_100),
                    ("Music", 900),
                ].map { .init(path: "\(home)/\($0)", bytes: $1 * 1_000_000) },
                unmeasured: isComplete
                    ? []
                    : ["Old projects", "Library/Mobile Documents/iCloud~md~obsidian"].map {
                        "\(home)/\($0)"
                    })
            // Something that is not in the list is taken for small.
            return all.applying(selection)
                ?? FilesSize(
                    selection: selection, bytes: all.bytes - 400_000_000,
                    folders: all.folders.filter { !selection.leftOut.contains($0.path) },
                    unmeasured: all.unmeasured)
        }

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
                    "It is only in iCloud and has to be downloaded for the backup, which needs 48 GB of space. This Mac has 31 GB free, and the backup may use 25 GB of that. Free up some space.",
                isOurs: true),
            MissedItem(
                path: "\(home)/Documents/Letters 2009.doc",
                reason: "read \(home)/Documents/Letters 2009.doc: input/output error"),
            MissedItem(
                path: "\(home)/Music/Music",
                reason:
                    "openfile for readdirnames failed: open \(home)/Music/Music: operation not permitted"
            ),
            FragileFile.inUse("\(home)/Virtual Machines/Linux.img"),
        ]

        static func situation(_ part: DemoPart, now: Date) throws -> Situation {
            switch part {
            case .unreadable:
                throw UnreadableStatus(reason: "cannot read status.json: the data is corrupted")
            case .firstBackup, .running: .running(progress(0.42), before(part, now: now))
            case .waiting, .firstWaiting, .firstOverdue:
                .running(.init(phase: .waiting), before(part, now: now))
            case .checking: .running(.init(phase: .checking), before(part, now: now))
            case .complete, .incomplete, .failed, .fullDisk, .diskMissing, .waitingForWiFi,
                .failedBeforeWiFi,
                .damaged,
                .noBackup:
                .idle(before(part, now: now))
            }
        }

        /// The status that is known then.
        static func before(_ part: DemoPart, now: Date) -> Status {
            var status = Status()
            func record(_ hoursAgo: Double, _ outcome: Status.Outcome) {
                let start = now - hoursAgo * 3600
                status.record(.init(start: start, end: start + 300, outcome: outcome))
            }
            switch part {
            case .firstBackup, .firstWaiting, .noBackup: return status
            case .firstOverdue: return status.shown(addedOn: now - 9 * 86_400, now: now)
            default: break
            }
            record(part == .diskMissing ? 26 : 2, .complete(vanished: []))
            switch part {
            case .incomplete: record(0.4, .incomplete(missed: missed))
            case .failed:
                // Other files have filled the disk to the last byte, so there cannot be a clean-up either.
                let why = Explanation(
                    FullDisk.backupDisk.cleanUpExplanation,
                    details: "unable to create lock in backend: open /Volumes/T7/Backfetch/locks/"
                        + "57e3-tmp-1374: no space left on device")
                status.planTidyUp(now: now, problem: why, inDays: 0)
                record(0.4, .failed(reason: why.words, details: why.details))
            case .fullDisk:
                status.planTidyUp(
                    now: now, problem: Explanation(RepositoryError.spaceDidNotAppear), inDays: 1)
            case .diskMissing: record(0.4, .waitingForDisk)
            case .waitingForWiFi: record(0.4, .waitingForWiFi)
            case .failedBeforeWiFi:
                let why = Explanation(restic: "Stat: Access Denied.", exitCode: 1)
                record(1.4, .failed(reason: why.words, details: why.details))
                record(0.4, .waitingForWiFi)
            case .damaged:
                status.damage = "pack df8db4c5: does not exist"
                record(0.4, .incomplete(missed: Array(missed.prefix(1))))
            case .firstBackup, .firstWaiting, .firstOverdue, .noBackup, .complete, .running,
                .waiting,
                .checking, .unreadable:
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
