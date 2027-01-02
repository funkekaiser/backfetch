import Foundation

/// What the windows and the Terminal commands can ask for about Backfetch as a whole: the settings, the list of
/// destinations, and what exists only once. ``DestinationBackend`` has the rest. They use nothing else of Backfetch.
///
/// Errors have a description for the user. Cancelling the task of a call ends it, and what it had begun does no
/// harm.
public protocol Backend: Sendable {
    // MARK: Settings

    /// The settings with the list of destinations, or nil if Backfetch is not set up on this Mac and in this account.
    /// The list can be empty. Only reads a small file of ours, so it can be asked every few seconds.
    ///
    /// Throws ``DamagedSettings``. Show that like a problem, never as "not set up".
    func settings() async throws -> BackupSettings?

    /// Everything about one destination. Also for an ID that is not in the list (any more): then its situation is
    /// ``Situation/notSetUp``, and everything else throws ``UnknownDestination``.
    func destination(_ id: UUID) async -> any DestinationBackend

    /// Changes what is backed up, from the next backup on. What is left out now stays in older backups.
    func change(_ selection: Selection) async throws

    /// Turns on or off that the app opens at login. The backups run in either case.
    func setOpensAtLogin(_ isOn: Bool) async throws

    /// Stops all backups, waits for their end, and turns off the hourly backups and opening at login, until
    /// ``turnOn()``. Backups, settings and keys stay. Can take a minute.
    ///
    /// If this throws, ``BackupSettings/isTurnedOff`` says whether it counts. If so, no new backup starts, and the
    /// hourly repair does the rest.
    func turnOff() async throws

    /// Undoes ``turnOff()`` and starts a backup to every destination.
    ///
    /// If this throws, ``BackupSettings/isTurnedOff`` says whether it counts. If not, the hourly repair does the rest.
    func turnOn() async throws

    /// Removes background jobs that belong to no destination, and applies the setting
    /// for opening at login. The app calls this when it opens and once an hour, also before setup and with damaged
    /// settings, and then ``DestinationBackend/repairBackgroundJob()`` for each destination.
    func repairSharedParts() async throws

    /// Stops the backups to a destination and takes it off the list. A running backup is stopped first, which can take
    /// a minute. The backups that are stored there stay as they are, and so does the recovery key on this Mac. It is
    /// fine if the destination is gone already.
    ///
    /// If this throws, it is still in the list, and the hourly repair turns its backups on again.
    func remove(_ id: UUID) async throws

    // MARK: A new destination
    // In this order. It can be broken off after every step and begun again. No backup goes there before
    // `finishSetup`, and the other destinations never notice anything.

    /// Makes the SSH key of Backfetch if there is none, and asks the server for its own key.
    ///
    /// The user has to add the first to the server and compare the fingerprint of the second. Only then put it
    /// into the ``Destination/SFTP``: whoever is in between could have answered.
    func sshKeys(host: String, port: Int) async throws -> SSHKeys

    /// The public SSH key of Backfetch, one line for the file `authorized_keys` on a server. Makes one if there is none.
    func sshKey() async throws -> String

    /// Checks that the destination can be used, and creates an empty repository. If the folder does not exist, but the
    /// one around it does, this creates it.
    ///
    /// Never changes a backup that is there already, but refuses that destination, and also the disk and the repository
    /// of every other destination. The one exception is the empty repository of a setup that was broken off, which is
    /// used again with its key.
    ///
    /// All destinations have the same recovery key. It is only made here if there is none, and never while any
    /// destination is in the list.
    func prepare(_ destination: NewDestination) async throws

    /// What was chosen to be backed up in a setup that was not finished, for example because macOS has opened the app
    /// again. Nil if there is nothing, or if it cannot be used. Then the user has to choose again.
    func unfinishedChoice() async -> Selection?

    /// Saves that choice. ``finishSetup(keyGroups:selection:sizeLimit:)`` removes it again. No backup ever uses it.
    func saveUnfinishedChoice(_ selection: Selection) async throws

    /// Opens the folders that macOS protects, so that it asks its questions now and not during a backup.
    ///
    /// Reads and downloads no files. Can take minutes, because the user has to answer. Call it again to look at
    /// what has changed in System Settings.
    ///
    /// - Parameter parts: what is backed up in addition to the files. What the user has left out does not matter: it can
    ///   be taken back later.
    /// - Returns: every folder that was tried, also those that cannot be opened.
    func askForFolders(_ parts: Set<Selection.Part>) async throws -> [FolderAccess]

    /// How many bytes the files take up that would be backed up. Those that are only in iCloud count with their full
    /// size, and nothing is read or downloaded. Can take minutes.
    ///
    /// Folders that cannot be opened, and those whose list of contents is only in iCloud, are only named in it.
    func filesSize(_ selection: Selection) async throws -> FilesSize

    /// How many bytes of backups fit on the disk from ``prepare(_:)`` right now. Nil for a server, and if nobody knows.
    func roomOnDisk() async throws -> Int64?

    /// The sheet for the destination from ``prepare(_:)``, to print. Unless the key was made in this setup, macOS first
    /// asks for Touch ID or the password, and this throws if the user cancels.
    ///
    /// Do not keep it, or save it anywhere.
    func newRecoverySheet() async throws -> RecoverySheet

    /// Checks three groups of the recovery key, adds the destination to the list, turns on its hourly backups and starts
    /// the first one.
    ///
    /// Throws ``HourlyBackupsOff`` if only the last part failed. The destination is in the list then, and this must not
    /// be done again.
    ///
    /// - Parameters:
    ///   - keyGroups: what the user has typed from the printed sheet, by the numbers that
    ///     ``RecoveryKey/randomGroups()`` gave. If one is wrong, this throws ``RecoveryKey/WrongGroups``, and
    ///     nothing is saved.
    ///   - selection: what to back up. All destinations have the same. So if there are others, this throws if it has
    ///     other parts than they do, and what it leaves out is then left out at all of them.
    ///   - sizeLimit: how many bytes the backups may take there. Ignored for a disk.
    /// - Returns: the ID of the new destination.
    @discardableResult
    func finishSetup(
        keyGroups: [Int: String], selection: Selection, sizeLimit: Int64?
    ) async throws -> UUID

    // MARK: The yearly question

    /// When to ask again whether the recovery sheets are still there. Nil if nothing is saved yet. Showing the sheet and
    /// finishing setup begin a new year, but only with one destination: the question is about all sheets.
    func sheetReminder() async throws -> SheetReminder?

    /// Saves that the user was asked, or has answered.
    func save(_ reminder: SheetReminder) async throws

    // MARK: The log

    /// The text file with the log. Throws if there is none.
    func logFile() async throws -> URL

    // MARK: Other backups

    /// Removes the volumes and files that ``DestinationBackend/mountBackups()`` has left after a crash. The app calls this
    /// when it opens. What does not work is tried again the next time.
    func removeOldVolumes() async

    /// Opens the backups of another Mac, or of a destination that is no longer in the list, to restore from them.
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

/// What can be asked for about one destination and its backups. Nothing that happens here reaches another one.
public protocol DestinationBackend: StoredBackups {
    /// The one in the list of ``BackupSettings/destinations``.
    var id: UUID { get }

    /// How things are right now. Only reads small files of ours, so it can be asked every few seconds.
    ///
    /// Throws ``DamagedSettings`` or ``UnreadableStatus``. Show that like a problem, never as "not set up".
    func situation() async throws -> Situation

    /// Asks launchd for a backup and returns without waiting for it. If one is running or waiting already, nothing
    /// happens.
    func backUpNow() async throws

    /// Asks the running or waiting backup to stop, and returns without waiting for its end. If there is none, nothing
    /// happens. Backups that are stored already stay.
    func stop() async throws

    /// Turns the hourly backups on again if something is wrong with them, for example because the app was moved. While
    /// Backfetch is turned off, it makes sure of the opposite. Does nothing for a destination that is not in the list.
    /// The app calls this when it opens and once an hour.
    func repairBackgroundJob() async throws

    /// Changes how many bytes the backups may take, from the next backup on. Throws if they go to a disk.
    func setSizeLimit(_ bytes: Int64) async throws

    /// The sheet with the recovery key and what a restore from this destination needs, to print. macOS first asks for
    /// Touch ID or the password, and this throws if the user cancels. It also throws if the saved key does not open the
    /// backups.
    ///
    /// Do not keep it, or save it anywhere.
    func recoverySheet() async throws -> RecoverySheet

    /// Saves the recovery key again if macOS no longer lets Backfetch read it, for example after an update. It is the same
    /// for all destinations.
    ///
    /// First opens the backups with it. If that fails, this throws and the saved one stays as it is.
    func enterKeyAgain(_ key: RecoveryKey) async throws

    /// Changes how Backfetch gets to the backups that are there already. Never makes a new repository.
    ///
    /// First opens the backups with the new login, and finds out whether they can be changed. If that fails, or if they
    /// are not the same backups as before, this throws, and the old login stays as it is. Also throws while a backup to
    /// this destination is running or waiting.
    ///
    /// - Parameter key: see ``enterKeyAgain(_:)``. Nil if the saved one still works.
    func changeLogin(to login: NewLogin, key: RecoveryKey?) async throws

    /// Shows all backups there as a read-only volume, for Finder. It goes when this app ends, at the latest.
    ///
    /// Changes nothing in the backups and needs no lock, so it works during a backup and while Backfetch is turned off.
    /// Throws ``NoBackupsYet``, or ``BrowseProblem`` if there is more to say than the message.
    func mountBackups() async throws -> any MountedBackups
}

/// All backups of one destination as a volume on this Mac. New backups appear in it by themselves.
public protocol MountedBackups: AnyObject, Sendable {
    /// Where it is. Nil once it is gone, for example because the user has ejected it in Finder.
    var folder: URL? { get }
    /// Whether some backups are known to be damaged: they are not in it, or some of their files cannot be opened.
    var areSomeDamaged: Bool { get }
    /// Removes it like Finder does. Throws ``BackupsInUse`` if a program still has something open after some seconds.
    /// Fine if it is gone.
    func eject() async throws
    /// Removes it, also while a program has something open.
    func stop() async throws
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
