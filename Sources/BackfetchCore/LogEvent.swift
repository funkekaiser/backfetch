import Foundation

/// Everything that can be in the log. The user may send it to somebody else, so it never has names of files, servers or
/// users in it: there is no case with a text of any kind, only with numbers and with what is listed here.
public enum LogEvent: Equatable, Sendable {
    /// The menu bar app was opened.
    case appOpened(Versions)
    /// The user has turned Backfetch off.
    case turnedOff
    /// The user has turned it on again.
    case turnedOn
    /// A backup has its turn.
    case backupStarted(isRequested: Bool, Versions)
    /// A backup ended, or was not begun because its location was away.
    case backupEnded(BackupEnd)
    /// The search for damage begins.
    case checkStarted
    /// It ended, with a problem or without.
    case checkEnded(LogProblem?)
    /// The removal of old backups or of leftovers begins.
    case cleanUpStarted
    /// It ended, with a problem or without.
    case cleanUpEnded(LogProblem?)
    /// The background job gave up without a result.
    case jobFailed(LogProblem)
    /// macOS could not be told to run the background job.
    case jobNotSetUp(LogProblem)

    /// The versions that a line names.
    public struct Versions: Equatable, Sendable {
        private var text: String

        /// - Parameters:
        ///   - app: such as "1.2.3". Nil for a development version.
        ///   - system: of macOS.
        public init(app: String?, system: OperatingSystemVersion) {
            // It comes from a file, and is the only text from outside.
            let isNumber = app?.wholeMatch(of: /[0-9.]+/) != nil
            text =
                "Backfetch \(isNumber ? app ?? "" : "development version"), macOS "
                + "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)"
        }

        fileprivate var words: String { text }
    }

    /// How a backup ended.
    public enum BackupEnd: Equatable, Sendable {
        /// See ``Status/Outcome/complete(vanished:)``.
        case complete(vanished: Int)
        /// See ``Status/Outcome/incomplete(missed:)``.
        case incomplete(missed: Int)
        /// Nothing is missing, but the backups are known to be damaged.
        case mayNeedDamagedData
        /// See ``Status/Outcome/failed(reason:details:)``.
        case failed(LogProblem)
        /// See ``Status/Outcome/stopped``.
        case stopped
        /// See ``Status/Outcome/waitingForDisk``.
        case waitingForDisk
        /// See ``Status/Outcome/waitingForWiFi``.
        case waitingForWiFi

        /// Keeps only what may be in the log.
        ///
        /// - Parameters:
        ///   - isDamaged: whether the backups are known to be damaged.
        ///   - problem: why it failed, if more is known than the words for the user say.
        public init(
            _ outcome: Status.Outcome, isDamaged: Bool = false, problem: LogProblem? = nil
        ) {
            switch outcome {
            case .complete(let vanished): self = .complete(vanished: vanished.count)
            case .incomplete(missed: []) where isDamaged: self = .mayNeedDamagedData
            case .incomplete(let missed): self = .incomplete(missed: missed.count)
            case .failed(let reason, let details):
                self = .failed(problem ?? LogProblem(reason: reason, details: details))
            case .stopped: self = .stopped
            case .waitingForDisk: self = .waitingForDisk
            case .waitingForWiFi: self = .waitingForWiFi
            }
        }

        fileprivate var words: String {
            switch self {
            case .complete(0): "Backup ended: complete."
            case .complete(let count):
                "Backup ended: complete. Deleted or moved meanwhile: \(count)."
            case .incomplete(0): "Backup ended: incomplete. It is not known what is missing."
            case .incomplete(let count):
                "Backup ended: incomplete. Files or folders missed: \(count)."
            case .mayNeedDamagedData:
                "Backup ended: counts as incomplete, because it may need damaged data."
            case .failed(let problem): "Backup ended: failed. \(problem.words)"
            case .stopped: "Backup ended: stopped by the user or a shutdown."
            case .waitingForDisk: "No backup: the disk is not connected."
            case .waitingForWiFi: "No backup: this Mac is on a hotspot."
            }
        }
    }

    private var words: String {
        switch self {
        case .appOpened(let versions): "App opened. \(versions.words)."
        case .turnedOff: "Backfetch was turned off."
        case .turnedOn: "Backfetch was turned on again."
        case .backupStarted(let isRequested, let versions):
            "Backup started, \(isRequested ? "asked for by the user" : "automatic"). \(versions.words)."
        case .backupEnded(let end): end.words
        case .checkStarted: "Check started."
        case .checkEnded(nil): "Check ended: no damage found."
        case .checkEnded(let problem?): "Check ended with a problem. \(problem.words)"
        case .cleanUpStarted: "Clean-up started."
        case .cleanUpEnded(nil): "Clean-up ended."
        case .cleanUpEnded(let problem?): "Clean-up ended with a problem. \(problem.words)"
        case .jobFailed(let problem): "The background job gave up. \(problem.words)"
        case .jobNotSetUp(let problem):
            "The background job could not be set up or started. \(problem.words)"
        }
    }

    /// The line for the log, with its end.
    ///
    /// - Parameter location: nil if it is about no single one.
    public func line(at time: Date, in timeZone: TimeZone, location: LogLocation? = nil) -> String {
        let time = time.formatted(
            Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day()
                .dateTimeSeparator(.space).time(includingFractionalSeconds: false)
                .timeZone(separator: .omitted))
        return "\(time)  \(location.map { "\($0.name): " } ?? "")\(words)\n"
    }
}

/// Which backup location a line is about. Its name can be that of a server, so it gets a made-up one.
public struct LogLocation: Equatable, Sendable {
    /// Such as "Disk 3F2A".
    public let name: String

    /// - Parameters:
    ///   - id: made up when it was added. Its first characters are enough to tell a few apart.
    ///   - destination: nil if it is not known.
    public init(id: UUID, _ destination: Destination?) {
        let kind =
            switch destination {
            case .folder: "Disk"
            case .sftp: "Server"
            case .s3: "Cloud storage"
            case nil: "Location"
            }
        name = "\(kind) \(id.uuidString.prefix(4))"
    }
}

/// What went wrong, for the log. Words of restic or macOS, and our own for the user, can contain names. So they only choose
/// one of these, and are never in it.
public enum LogProblem: Equatable, Sendable {
    /// What restic, ssh or a provider has named clearly.
    case known(KnownCause)
    /// Known to be this disk.
    case full(FullDisk)
    /// What restic's exit code says.
    case restic(ResticFailure)
    /// The backup disk was pulled out.
    case diskDisconnected
    /// Nothing moved any more.
    case stoodStill
    /// Too little space on this Mac for files from iCloud.
    case noSpaceForDownloads
    /// A time limit was reached.
    case noAnswer
    /// The check found damage.
    case damaged
    /// The check was stopped after a sign of damage.
    case suspectedDamage
    /// A backup has a date in the future.
    case laterBackup
    /// Space is short, and there is no complete backup yet.
    case noCompleteBackup
    /// Space is short, and what may be removed is not enough.
    case tooLittleSpace
    /// Removing backups has freed hardly any space.
    case spaceDidNotAppear
    /// macOS did not turn on the background job, with the code of launchctl. Often it is not allowed in System Settings.
    case jobNotTurnedOn(Int32)
    /// Anything else that launchctl did not do, with its code.
    case launchctl(Int32)
    /// The file that tells macOS about the background job could not be changed.
    case jobNotSaved
    /// The program is not in an app.
    case noApp
    /// The app runs from a temporary place, because it was not moved after the download.
    case temporaryPlace
    /// The app is no longer where it was when it was opened.
    case appMoved
    /// The keychain refused, with its code.
    case keychain(Int32)
    /// It is not in the keychain.
    case noRecoveryKey
    /// The access keys of the storage provider are not in the keychain.
    case noStorageLogin
    /// A failed call of macOS, with its number.
    case system(Int32)
    /// Any other error, with nothing but its kind.
    case other(ErrorKind)
    /// There are only words, and none that we know.
    case unnamed

    /// The name of an error in the source code, and its number if it is one of macOS.
    public struct ErrorKind: Equatable, Sendable {
        fileprivate var words: String

        /// Takes nothing else from the error.
        public init(_ error: any Error) {
            let type = type(of: error)
            guard type is NSError.Type || error is CocoaError || error is POSIXError else {
                words = "\(type)"
                return
            }
            let error = error as NSError
            let domain =
                switch error.domain {
                case NSCocoaErrorDomain: "Cocoa"
                case NSPOSIXErrorDomain: "POSIX"
                default: "macOS"
                }
            words = "\(domain) error \(error.code)"
        }
    }

    /// Recognises what a status says about a failed backup.
    public init(reason: String, details: String?) {
        if let disk = [FullDisk.backupDisk, .mac].first(where: { disk in
            [disk.explanation, disk.cleanUpExplanation, disk.unfinishedCleanUpExplanation]
                .contains(reason)
        }) {
            self = .full(disk)
        } else if reason.hasPrefix(BackupWatch.stoodStill) {
            self = .stoodStill
        } else if reason == BackupWatch.noSpaceForDownloads {
            self = .noSpaceForDownloads
        } else {
            self = details.flatMap(KnownCause.init(in:)).map(Self.known) ?? .unnamed
        }
    }

    fileprivate var words: String {
        switch self {
        case .known(let cause):
            switch cause {
            case .noConnection: "The location cannot be reached."
            case .noSession: "The connection to the server ended at once."
            case .sshKeyRefused: "The server does not accept the SSH key."
            case .otherServerKey: "The server shows another key than before."
            case .folderRefused: "The server does not give access to the backup folder."
            case .folderNotMade: "The server did not make the backup folder."
            case .loginRefused: "The storage provider does not accept the access keys."
            case .noSpace: "There is not enough space, at the location or on this Mac."
            case .damagedData: "A part of the stored backups could not be read."
            }
        case .full(.backupDisk): "The backup disk is full."
        case .full(.mac): "This Mac is full."
        case .restic(.noRepository): "There are no backups at this place any more."
        case .restic(.locked): "Something else is using the backups."
        case .restic(.wrongPassword): "The recovery key does not open the backups."
        case .restic(.stopped): "It was stopped."
        case .restic(.other(let code)): "restic ended with code \(code)."
        case .diskDisconnected: "The backup disk was disconnected."
        case .stoodStill: "Nothing moved for an hour."
        case .noSpaceForDownloads: "This Mac has too little space for files from iCloud."
        case .noAnswer: "It took too long."
        case .damaged: "The backups are damaged."
        case .suspectedDamage: "It was stopped, after a sign of damage."
        case .laterBackup: "A backup has a date in the future."
        case .noCompleteBackup: "Space is short, but there is no complete backup yet."
        case .tooLittleSpace: "Even without old backups there is too little space."
        case .spaceDidNotAppear: "Removing old backups did not free the expected space."
        case .jobNotTurnedOn(let code):
            "macOS did not turn on the hourly backups (launchctl code \(code))."
        case .launchctl(let code): "launchctl ended with code \(code)."
        case .jobNotSaved: "A file in LaunchAgents could not be changed."
        case .noApp: "The program is not in Backfetch.app."
        case .temporaryPlace: "The app runs from a temporary place."
        case .appMoved: "The app was moved while it was open."
        case .keychain(let code): "The keychain refused, with code \(code)."
        case .noRecoveryKey: "The recovery key is not in the keychain."
        case .noStorageLogin: "The access keys are not in the keychain."
        case .system(let code): "macOS error \(code)."
        case .other(let kind): "\(kind.words)."
        case .unnamed: "The cause is only in the window of Backfetch, because it can contain names."
        }
    }
}
