import Foundation

/// Everything that the windows and the Terminal commands can ask for. They use nothing else of Backfetch.
///
/// Errors have a description for the user. Cancelling the task of a call ends it, and what it had begun does no
/// harm.
public protocol Backend: StoredBackups {
    // MARK: Backups

    /// How things are right now. Only reads small files of ours, so it can be asked every few seconds.
    ///
    /// Throws ``DamagedSettings`` or ``UnreadableStatus``. Show that like a problem, never as "not set up".
    func situation() async throws -> Situation

    /// Asks launchd for a backup and returns without waiting for it. If one is running already, nothing happens.
    func backUpNow() async throws

    /// Asks the running backup to stop, and returns without waiting for its end. If none is running, nothing
    /// happens. Backups that are stored already stay.
    func stop() async throws

    /// Turns the hourly backups on again if something is wrong with them, for example because the app was moved,
    /// and applies the setting for opening at login. The app calls this when it opens and once an hour. Does
    /// nothing before setup is finished.
    ///
    /// While Backfetch is turned off, it makes sure of the opposite.
    func repairBackgroundJob() async throws

    /// Stops a running backup, waits for its end, and turns off the hourly backups and opening at login, until
    /// ``turnOn()``. For both places. Backups, settings and keys stay. Can take a minute for each.
    ///
    /// If this throws, ``Configuration/isTurnedOff`` says whether it counts. If so, no new backup starts, and
    /// ``repairBackgroundJob()`` does the rest.
    func turnOff() async throws

    /// Undoes ``turnOff()`` and starts a backup.
    ///
    /// If this throws, ``Configuration/isTurnedOff`` says whether it counts. If not, ``repairBackgroundJob()``
    /// does the rest.
    func turnOn() async throws

    // MARK: Setup
    // In this order. It can be broken off after every step and begun again. No backup starts before
    // `finishSetup`. It can also be done again, for another place or after `DamagedSettings`. Until the end, the
    // old settings stay in force, and the backups in the old place are never changed.

    /// Makes the SSH key of Backfetch if there is none, and asks the server for its own key.
    ///
    /// The user has to add the first to the server and compare the fingerprint of the second. Only then put it
    /// into the ``Destination/SFTP``: whoever is in between could have answered.
    func sshKeys(host: String, port: Int) async throws -> SSHKeys

    /// Checks that the destination can be used, makes the recovery key and creates an empty repository. If the
    /// folder does not exist, but the one around it does, this creates it.
    ///
    /// Never changes a backup that is there already, but refuses that place. The one exception is the empty
    /// repository of a setup that was broken off, which is used again with its key. If there is a
    /// recovery key already, the new place gets the same one.
    func prepare(_ destination: NewDestination) async throws

    /// Opens the folders that macOS protects, so that it asks its questions now and not during a backup.
    ///
    /// Reads and downloads no files. Can take minutes, because the user has to answer. Call it again to look at
    /// what has changed in System Settings.
    ///
    /// - Returns: every folder that was tried, also those that cannot be opened.
    func askForFolders(_ scope: Selection.Scope) async throws -> [FolderAccess]

    /// How many bytes the files take up that would be backed up, for a suggestion for the size limit. Those that are
    /// only in iCloud count with their full size, and nothing is downloaded. Can take minutes.
    ///
    /// Folders that cannot be opened, and those whose list of contents is only in iCloud, are not in it.
    func filesSize(_ selection: Selection) async throws -> Int64

    /// The sheet with the recovery key, to print. Unless the key was made in this setup, macOS first asks for
    /// Touch ID or the password, and this throws if the user cancels. It also throws if the saved key does not open
    /// the backups in the place in use.
    ///
    /// Do not keep it, or save it anywhere.
    ///
    /// - Parameter forSetup: whether it is for the place from ``prepare(_:)``, and not for the one in use.
    func recoverySheet(forSetup: Bool) async throws -> RecoverySheet

    /// When to ask again whether the recovery sheet is still there. Nil if nothing is saved yet. Showing the sheet
    /// after setup and finishing setup begin a new year, but not with two places: the question is about both sheets.
    func sheetReminder() async throws -> SheetReminder?

    /// Saves that the user was asked, or has answered.
    func save(_ reminder: SheetReminder) async throws

    /// Checks three groups of the recovery key, saves the settings, turns on the hourly backups and starts the
    /// first one.
    ///
    /// Throws ``HourlyBackupsOff`` if only the last part failed. Setup is finished then and must not be done again.
    ///
    /// - Parameters:
    ///   - keyGroups: what the user has typed from the printed sheet, by the numbers that
    ///     ``RecoveryKey/randomGroups()`` gave. If one is wrong, this throws ``RecoveryKey/WrongGroups``, and
    ///     nothing is saved.
    ///   - selection: what to back up. If only the place changes, all other settings stay as they are.
    ///   - sizeLimit: how many bytes the backups may take in this place. Ignored for a disk.
    func finishSetup(
        keyGroups: [Int: String], selection: Selection, sizeLimit: Int64?
    ) async throws

    /// Saves the keys again if macOS no longer lets Backfetch read them, for example after an update.
    ///
    /// First opens the backup with them. If that fails, this throws and the saved keys stay as they are.
    ///
    /// - Parameter s3Keys: needed for S3 storage, otherwise nil.
    func enterKeysAgain(_ key: RecoveryKey, s3Keys: S3Keys?) async throws

    // MARK: Settings

    /// The settings, or nil if Backfetch is not set up on this Mac and in this account. Throws
    /// ``DamagedSettings``.
    func settings() async throws -> Configuration?

    /// Changes what is backed up, from the next backup on. What is left out now stays in older backups.
    func change(_ selection: Selection) async throws

    /// Changes how many bytes the backups may take, from the next backup on. Throws if they go to a disk.
    func setSizeLimit(_ bytes: Int64) async throws

    /// Turns on or off that the app opens at login. The backups run in either case.
    func setOpensAtLogin(_ isOn: Bool) async throws

    /// Stops the backups to the second place and forgets it, whichever place this is for. A running backup is stopped
    /// first, which can take a minute. The backups that are stored there stay as they are, and so does their recovery
    /// key on this Mac.
    ///
    /// If this throws, the place is either still set up, and ``repairBackgroundJob()`` turns its backups on again, or
    /// it is gone, and only small leftovers remain, which the next setup replaces.
    func removeSecondPlace() async throws

    // MARK: Restoring
    // The backups of this Mac are in `StoredBackups`.

    /// Opens the backups of another Mac, or of this one before it was set up anew, to restore from them.
    ///
    /// Works before and without setup. Writes nothing there, not even a lock, and removes nothing. Saves no
    /// settings and no keys: they are gone once the result is.
    ///
    /// - Parameters:
    ///   - place: for a server, call ``sshKeys(host:port:)`` first, as in setup.
    ///   - key: from the recovery sheet.
    func openExisting(
        _ place: NewDestination, key: RecoveryKey
    ) async throws -> any StoredBackups
}

/// Backups that can be looked at and restored: the ones of this Mac, or others that were opened with their key.
///
/// All calls throw ``DestinationNotConnected`` if the backup disk is not there.
public protocol StoredBackups: Sendable {
    /// All backups that can be restored, newest first, also incomplete ones.
    ///
    /// Throws ``UnreadableBackups``, which has the others, if some cannot be read.
    func snapshots() async throws -> [Snapshot]

    /// What is directly in a folder of one backup, sorted by name.
    ///
    /// Throws ``RestoreError/notInSnapshot(_:)`` if the backup does not have this folder.
    ///
    /// - Parameters:
    ///   - snapshotID: from ``snapshots()``.
    ///   - folder: a full path as in the backup, `/` for the top.
    func files(in snapshotID: String, folder: String) async throws -> [BackedUpItem]

    /// Searches backups for all versions of a file. Each different one is in the result once.
    ///
    /// Writes nothing, not even a lock, so it can run during a backup.
    ///
    /// - Parameters:
    ///   - path: a full path as in the backup. Not found where the file had another name or place.
    ///   - snapshots: from ``snapshots()``.
    ///   - onProgress: never called twice at the same time.
    func versions(
        of path: String, in snapshots: [Snapshot],
        onProgress: @escaping @Sendable (SearchProgress) -> Void
    ) async throws -> FileVersions

    /// Restores files and folders into a new folder, and never changes anything that exists.
    ///
    /// They keep their full path in it. Throws if nothing was restored. If something is missing, the result
    /// says so. When cancelled, what was already restored stays in ``RestoreResult/unfinished(_:)``.
    ///
    /// - Parameters:
    ///   - paths: full paths as in the backup. A folder includes its contents.
    ///   - snapshotID: from ``snapshots()``.
    ///   - folder: must not exist yet, but the folder it is in must.
    ///   - onProgress: called about once a second, never twice at the same time.
    func restore(
        _ paths: [String], from snapshotID: String, into folder: URL,
        onProgress: @escaping @Sendable (RestoreProgress) -> Void
    ) async throws -> RestoreResult
}

/// The keys of both sides of an SSH connection.
public struct SSHKeys: Equatable, Sendable {
    /// The public key of Backfetch, one line for the file `authorized_keys` on the server.
    public var ours: String
    /// What the server has shown. Not to be trusted before the user has compared the fingerprint.
    public var server: SSHHostKey

    /// Creates a value.
    public init(ours: String, server: SSHHostKey) {
        self.ours = ours
        self.server = server
    }
}

/// Where the user wants the backups to go, with what is needed to get there for the first time.
public enum NewDestination: Equatable, Sendable {
    /// A folder on a disk, as picked by the user.
    case folder(URL)
    /// A server, with the host key that the user has confirmed.
    case sftp(Destination.SFTP)
    /// S3-compatible storage.
    case s3(Destination.S3, S3Keys)
}

/// The access keys for S3 storage.
///
/// Deliberately not `Codable`, and it prints as a placeholder, to keep them out of files and logs.
public struct S3Keys: Equatable, Sendable, CustomStringConvertible {
    /// The public part.
    public let id: String
    /// The secret part.
    public let secret: String

    /// Creates a value.
    public init(id: String, secret: String) {
        self.id = id
        self.secret = secret
    }

    /// A placeholder.
    public var description: String { "(S3 keys)" }
}

/// Whether Backfetch may open a folder.
public struct FolderAccess: Equatable, Sendable {
    /// What macOS said.
    public enum Answer: Equatable, Sendable {
        /// It can be opened.
        case allowed
        /// It cannot, so every backup would be incomplete.
        case refused
        /// Nobody has answered the question of macOS in time, so every backup would fail.
        case unanswered
    }

    /// The full path.
    public var path: String
    /// What macOS said.
    public var answer: Answer

    /// Creates a value.
    public init(path: String, answer: Answer) {
        self.path = path
        self.answer = answer
    }
}

/// The settings cannot be read, so there are no backups until setup is done again.
public struct DamagedSettings: Error, Equatable, CustomStringConvertible {
    /// Whose settings. Those of the first place are needed for both.
    public var place: Place

    /// Creates the error.
    public init(place: Place = .first) { self.place = place }

    /// For the user.
    public var description: String {
        if place == .second {
            return
                "The settings of your second backup place are damaged, so nothing is being backed up there. "
                + "Backups to the first place go on. Set up the second place again and choose a new folder "
                + "for the backups. Those you have already are not changed, and their recovery sheet still "
                + "opens them."
        }
        return
            "The settings of Backfetch are damaged, so nothing is being backed up. Set up Backfetch again and choose "
            + "a new folder for the backups. Those you have already are not changed, and your recovery "
            + "sheet still opens them."
    }
}

/// The status cannot be read. The next backup puts it aside.
public struct UnreadableStatus: Error, Equatable, CustomStringConvertible {
    /// Why, for programmers.
    public var reason: String

    /// Creates the error.
    public init(reason: String) { self.reason = reason }

    /// For the user.
    public var description: String {
        "Backfetch cannot read how your last backups went. A new backup solves this."
    }
}

/// Setup is finished, but macOS does not start the backups.
public struct HourlyBackupsOff: Error, Equatable, CustomStringConvertible {
    /// Why, for the user.
    public var reason: String
    /// To which place.
    public var place: Place

    /// Creates the error.
    public init(reason: String, place: Place = .first) {
        self.reason = reason
        self.place = place
    }

    /// For the user.
    public var description: String {
        let start =
            place == .first
            ? "Backfetch is set up, but nothing is being backed up yet."
            : "The second place is set up, but nothing is being backed up there yet."
        return "\(start) \(reason) Backfetch tries again every hour."
    }
}

/// The backup disk is not connected.
public struct DestinationNotConnected: Error, Equatable, CustomStringConvertible {
    /// Creates the error.
    public init() {}

    /// For the user.
    public var description: String { "The backup disk is not connected. Connect it and try again." }
}

/// Some backups are damaged, so they are missing from the list.
public struct UnreadableBackups: Error, Equatable, CustomStringConvertible {
    /// Those that can be restored, newest first.
    public var others: [Snapshot]

    /// Creates the error.
    public init(others: [Snapshot]) { self.others = others }

    /// For the user.
    public var description: String {
        others.isEmpty
            ? "None of the backups in this place can be read. They are damaged."
            : "Some backups in this place are damaged and missing from this list. The others can be restored."
    }
}

/// A file or folder in a backup.
public struct BackedUpItem: Equatable, Sendable {
    /// What it is.
    public enum Kind: Equatable, Sendable {
        /// An ordinary file.
        case file
        /// A folder.
        case folder
        /// Anything else, such as a symbolic link.
        case other
    }

    /// The full path.
    public var path: String
    /// What it is.
    public var kind: Kind
    /// In bytes. Nil for anything but a file.
    public var size: Int64?
    /// When it last changed.
    public var modified: Date

    /// Creates a value.
    public init(path: String, kind: Kind, size: Int64?, modified: Date) {
        self.path = path
        self.kind = kind
        self.size = size
        self.modified = modified
    }
}

/// How far a restore has got.
public struct RestoreProgress: Equatable, Sendable {
    /// Files and folders finished so far.
    public var filesDone: Int
    /// All that will be restored.
    public var totalFiles: Int
    /// Bytes finished so far.
    public var bytesDone: Int64
    /// All bytes that will be restored.
    public var totalBytes: Int64

    /// Creates a value.
    public init(filesDone: Int, totalFiles: Int, bytesDone: Int64, totalBytes: Int64) {
        self.filesDone = filesDone
        self.totalFiles = totalFiles
        self.bytesDone = bytesDone
        self.totalBytes = totalBytes
    }
}
