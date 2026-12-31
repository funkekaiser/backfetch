import BackfetchCore
import Foundation
import Synchronization

/// Everything that is done with a repository, except for the backup itself. All calls block.
package struct Repository: Sendable {
    /// Starts restic for this repository.
    package var restic: ResticRunner
    /// Asked before each command and about once a second while it runs. A returned reason stops it
    /// with ``ResticFailure/stopped``.
    var shouldStop: @Sendable () -> String? = { nil }
    /// In seconds, for commands that take seconds. A server that no longer answers must not block a
    /// backup for ever.
    var shortCommandLimit: TimeInterval = 5 * 60
    /// The same for commands that can take hours with a large backup.
    var longCommandLimit: TimeInterval = 12 * 60 * 60
    /// Off for a repository that another Mac may be using. Then a restore works without a lock and removes none:
    /// `restic unlock` takes a lock for abandoned if it has the name of this Mac and names a process that does
    /// not run here. Two Macs can have the same name, and without its lock a running backup can lose data.
    ///
    /// Also off for a restore from a disk that is too full for a lock.
    var mayLock = true
    /// The space where a restore writes to, or nil if it cannot be measured, which is no reason to stop.
    var spaceForRestore: @Sendable (_ folder: String) -> RestoreSpace? = Volumes.spaceForRestore

    package init(restic: ResticRunner) {
        self.restic = restic
    }

    /// Checks that the repository can be reached and that the password fits.
    ///
    /// - Parameter timeLimit: restic tries again for up to 15 minutes, which is too long to wait.
    /// - Returns: the ID of the repository, which stays the same for its whole life.
    @discardableResult
    package func open(timeLimit: TimeInterval = 30) throws -> String {
        var impatient = self
        impatient.restic.timeToStop = { [restic] in min(restic.timeToStop(), 2) }
        // Without a lock, nothing is left behind if restic has to be killed.
        let lines = try impatient.run(["cat", "config", "--json", "--no-lock"], timeLimit)
        // Not parsed as a whole, because a warning can end up between any two of its lines.
        for line in lines {
            if let match = line.firstMatch(of: /"id": *"([0-9a-f]{64})"/) {
                return String(match.1)
            }
        }
        throw RepositoryError.unexpectedOutput(lines.last ?? "")
    }

    /// Throws if nothing can be saved there with this login. Leaves nothing behind.
    func refuseReadOnly() throws {
        do {
            // Only for the lock that restic writes for it, and removes again.
            try run(["cat", "config", "--json"], 30)
        } catch let error as RepositoryError
            where [.folderRefused, .loginRefused].contains(error.knownCause)
        {
            throw error
        } catch RepositoryError.restic(.stopped, let reason) {
            throw RepositoryError.restic(.stopped, reason: reason)
        } catch is RepositoryError {
            // Such as a full server, or an old lock. That is no reason to keep another login.
        }
    }

    /// Creates the repository and returns its ID. Only for setup: during a backup, a missing
    /// repository means that something is wrong, such as a disk that is not connected.
    package func create() throws -> String {
        do {
            try open()
            throw RepositoryError.alreadyExists
        } catch RepositoryError.restic(.wrongPassword, _) {
            throw RepositoryError.alreadyExists
        } catch RepositoryError.restic(.noRepository, _) {
            // As it should be. restic checks again and never replaces an existing one.
        }
        try run(["init", "--json"])
        return try open()
    }

    /// Removes locks of restic processes that no longer run. Locks in use stay.
    func unlockStale() throws {
        try run(["unlock"], shortCommandLimit)
    }

    /// All snapshots, including those that Backfetch did not make. Throws if one is damaged.
    package func snapshots() throws -> [Snapshot] {
        try list([])
    }

    /// Reads a snapshot back from the repository, and throws if it is not there.
    ///
    /// - Parameter id: the full ID. Abbreviations and "latest" are refused.
    @discardableResult
    package func confirm(snapshotID id: String) throws -> Snapshot {
        try confirm(snapshotID: id, timeLimit: shortCommandLimit)
    }

    private func confirm(snapshotID id: String, timeLimit: TimeInterval) throws -> Snapshot {
        let found = try list(["--", id], timeLimit)
        guard let snapshot = found.first, found.count == 1, snapshot.id == id else {
            throw RepositoryError.unexpectedOutput("There is no snapshot with the ID \(id).")
        }
        return snapshot
    }

    /// All snapshots that can be read, for choosing a parent, and the IDs of the others. A damaged one must
    /// not stop new backups.
    func readableSnapshots() throws -> (snapshots: [Snapshot], unreadable: [String]) {
        do {
            return (try snapshots(), [])
        } catch RepositoryError.restic(.other, _), RepositoryError.unexpectedOutput,
            RepositoryError.noAnswer
        {
            // Probably one of them is damaged. restic then shows none, or tries for 15 minutes to read
            // it. So they are read one by one. If the destination is gone, this fails as well.
        }
        var found: [Snapshot] = []
        var unreadable: [String] = []
        for id in try snapshotIDs() {
            do {
                found.append(try confirm(snapshotID: id, timeLimit: min(30, shortCommandLimit)))
            } catch RepositoryError.restic(.other, _), RepositoryError.unexpectedOutput,
                RepositoryError.noAnswer
            {
                unreadable.append(id)
            }
        }
        return (found, unreadable)
    }

    /// The IDs of all snapshots, also of damaged ones.
    func snapshotIDs() throws -> [String] {
        try run(["list", "snapshots", "--no-cache", "--no-lock"], shortCommandLimit)
            .filter { $0.wholeMatch(of: /[0-9a-f]{64}/) != nil }
    }

    /// Looks up files in a snapshot. Those that are not in it, or cannot be looked up, are missing from
    /// the result.
    ///
    /// - Parameter paths: absolute paths, spelled as in the snapshot.
    func files(
        _ paths: [String], in snapshotID: String, timeLimit: TimeInterval = 30 * 60
    ) throws -> [SnapshotFile] {
        // By bytes, as in restic. For Swift, both Unicode forms of an umlaut are equal.
        let wanted = Set(paths.map { Array($0.utf8) })
        let found = Mutex<[SnapshotFile]>([])
        // Without the paths, because restic would compare every file with each of them: 500 paths took
        // two minutes for 200,000 files, the whole list takes 2 to 3 seconds.
        let exit = try exit(
            of: ["ls", "--json", "--no-lock", "--", snapshotID], timeLimit: timeLimit,
            onLine: { line in
                let file = SnapshotFile(line: line) { wanted.contains(Array($0.utf8)) }
                if let file { found.withLock { $0.append(file) } }
            })
        do {
            try Self.throwIfFailed(exit, [])
        } catch RepositoryError.restic(.other, _), RepositoryError.noAnswer {
            // For example a damaged part of the snapshot. That must not stop new backups.
        }
        return found.withLock { $0 }
    }

    /// Makes a copy of a snapshot without these files and folders, to be used as parent, so that restic
    /// reads them in full. See ``ResticArguments/reduce(parent:excludeFile:)``.
    ///
    /// - Returns: the copy. Remove it with ``remove(reducedParents:)``.
    func reduce(parent: String, without paths: [String], temporaryFolder: URL) throws -> Snapshot {
        var repository = self
        repository.restic.environment["TZ"] = ResticArguments.timeZone
        let lines = try Self.withPatternFile(for: paths, in: temporaryFolder) { file in
            try repository.run(
                ResticArguments.reduce(parent: parent, excludeFile: file.path),
                longCommandLimit)
        }
        // restic shows only the start of the new ID.
        guard
            let match = lines.lazy.compactMap({
                $0.wholeMatch(of: /saved new snapshot ([0-9a-f]+)/)
            }).first,
            let copy = try list(["--", String(match.1)]).first, copy.isReducedParent,
            copy.original == parent
        else { throw RepositoryError.unexpectedOutput(lines.last ?? "") }
        return copy
    }

    /// Removes copies that ``reduce(parent:without:temporaryFolder:)`` made. Nothing is lost with them,
    /// because each contains less than the snapshot that it was made from. Never removes a backup.
    func remove(reducedParents copies: [Snapshot]) throws {
        let ids = copies.filter(\.isReducedParent).map(\.id)
        if !ids.isEmpty { try run(["forget", "--"] + ids, shortCommandLimit) }
    }

    /// Writes the paths to a temporary file for `--exclude-file` or `--include-file`, because a long list
    /// might not fit into the arguments.
    static func withPatternFile<Result>(
        for paths: [String], in folder: URL, _ body: (URL) throws -> Result
    ) throws -> Result {
        let file = folder.appending(path: "backfetch-patterns-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: file) }
        let lines = paths.map { ResticPattern.fileLine(for: $0) + "\n" }.joined()
        do {
            try Data(lines.utf8).write(to: file, options: .withoutOverwriting)
        } catch CocoaError.fileWriteOutOfSpace {
            throw NotStarted(description: FullDisk.mac.explanation)
        } catch {
            throw NotStarted(
                description:
                    "Backfetch could not write a temporary file on this Mac. \(Explanation.noHarm)"
                    + " Restart the Mac and try again.",
                details: error.localizedDescription)
        }
        return try body(file)
    }

    /// Adds a tag to a snapshot.
    ///
    /// - Returns: the new ID of the snapshot. The old one is gone.
    @discardableResult
    func label(snapshotID id: String, with tag: String) throws -> String {
        let lines = try run(["tag", "--json", "--add", tag, "--", id], shortCommandLimit)
        let changes = lines.compactMap {
            try? Self.decoder.decode(TagChange.self, from: Data($0.utf8))
        }
        guard let change = changes.first(where: { $0.oldSnapshotId == id }),
            try confirm(snapshotID: change.newSnapshotId).tags.contains(tag)
        else { throw RepositoryError.unexpectedOutput(lines.last ?? "") }
        return change.newSnapshotId
    }

    /// Checks the repository, removes old backups and frees their space. This is the only place in Backfetch
    /// that removes backups, and it stops at the first problem.
    ///
    /// First it thins them out. Only if space is still missing, it removes the oldest ones, as few as possible,
    /// and none if even all that may go would not be enough.
    ///
    /// - Parameters:
    ///   - newest: the time of the backup that has just run. If another one has a later date, the clock is or
    ///     was wrong, and dates do not say what is old.
    ///   - freeSpace: bytes free on the backup disk, or nil if that is not known.
    ///   - missing: how many bytes still have to be freed. Not positive if there is enough space.
    ///   - onCleanCheck: called before anything is removed, which can take hours.
    func tidyUp(
        newest: Date, freeSpace: () -> Int64? = { nil },
        missing: () throws -> Int64 = { 0 }, onCleanCheck: () throws -> Void
    ) throws {
        try check()
        try onCleanCheck()
        let snapshots = try snapshots()
        let later = snapshots.filter { $0.isOurs && $0.time > newest }
        if let last = later.map(\.time).max() { throw RepositoryError.laterBackup(last) }
        try remove(reducedParents: Snapshot.leftovers(in: snapshots))
        let isSpaceShort = try missing() > 0
        try run(Retention.forgetArguments, longCommandLimit)
        try prune(freeSpace: freeSpace, isSpaceShort: isSpaceShort)

        let missingBefore = try missing()
        guard missingBefore > 0 else { return }
        let old = try oldestBackups(thatFree: missingBefore)
        try run(["forget", "--"] + old.map(\.id), longCommandLimit)
        try prune(freeSpace: freeSpace, isSpaceShort: true)
        // Half is enough, because other programs write to the disk as well.
        if try missing() > missingBefore / 2 { throw RepositoryError.spaceDidNotAppear }
    }

    /// The smallest number of oldest backups whose removal frees this many bytes. Only calculates. Throws if
    /// even all that may be removed are not enough.
    private func oldestBackups(thatFree bytes: Int64) throws -> [Snapshot] {
        let all = try snapshots()
        guard all.contains(where: \.isComplete) else { throw RepositoryError.noCompleteBackup }
        let removable = Retention.removable(all)
        // The size of a backup says nothing, because it shares most of its data with others. So we compare what
        // all of them need with what those that stay need.
        let total = try size(of: all)
        func isEnough(_ count: Int) throws -> Bool {
            let old = Set(removable.prefix(count).map(\.id))
            return total - (try size(of: all.filter { !old.contains($0.id) })) >= bytes
        }
        guard !removable.isEmpty, try isEnough(removable.count) else {
            throw RepositoryError.tooLittleSpace
        }
        var (tooFew, enough) = (0, removable.count)
        while enough - tooFew > 1 {
            let middle = (tooFew + enough) / 2
            if try isEnough(middle) { enough = middle } else { tooFew = middle }
        }
        return Array(removable.prefix(enough))
    }

    /// How many bytes the data of these snapshots takes in the repository. What several of them use counts once.
    func size(of snapshots: [Snapshot]) throws -> Int64 {
        // Without any, restic would take all.
        if snapshots.isEmpty { return 0 }
        let lines = try run(
            ["stats", "--json", "--mode", "raw-data", "--no-lock", "--"] + snapshots.map(\.id),
            longCommandLimit)
        let results = lines.compactMap {
            try? Self.decoder.decode(Statistics.self, from: Data($0.utf8))
        }
        guard let result = results.first, result.snapshotsCount == snapshots.count else {
            throw RepositoryError.unexpectedOutput(lines.last ?? "")
        }
        return result.totalSize
    }

    /// Frees the space of data that no snapshot uses: what removed snapshots and failed backups left
    /// behind. Never removes a snapshot. Not done with `forget --prune`, which does nothing if it removes no
    /// snapshot.
    ///
    /// restic writes what it keeps of a file before it deletes the file. So on a disk, each step handles at most
    /// half of the free space, and there is another one as long as that helps.
    ///
    /// - Parameter isSpaceShort: frees everything. Otherwise restic leaves up to 5% unused, which is quicker.
    func prune(freeSpace: () -> Int64? = { nil }, isSpaceShort: Bool) throws {
        let command = ["prune"] + (isSpaceShort ? ["--max-unused", "0"] : [])
        guard var free = freeSpace() else {
            try run(command, longCommandLimit)
            return
        }
        while true {
            try run(command + ["--max-repack-size", "\(free / 2)"], longCommandLimit)
            guard let now = freeSpace(), now > free + free / 100 else { return }
            free = now
        }
    }

    /// Checks that the repository is consistent and that no stored file is missing. Does not read the contents
    /// of files again, so it does not notice if they have changed.
    ///
    /// Throws ``RepositoryError/damaged(_:)`` for damage, ``RepositoryError/suspectedDamage(_:)`` if it was stopped after a
    /// sign of that, and another error if the check could not finish.
    package func check() throws {
        let lines = Mutex<(all: [String], beforeStop: [String]?)>(([], nil))
        var watched = self
        watched.shouldStop = {
            let reason = shouldStop()
            if reason != nil { lines.withLock { $0.beforeStop = $0.beforeStop ?? $0.all } }
            return reason
        }
        let exit: ResticRunner.Exit
        do {
            exit = try watched.exit(
                of: lockArguments + ["check", "--json"], timeLimit: longCommandLimit,
                onLine: { line in lines.withLock { $0.all.append(line) } })
        } catch RepositoryError.restic(.stopped, let reason) {
            // Only the first problem counts, and only from before the stop. After a stop or without a connection, restic
            // finds fault with an intact repository too, and calls all its files missing.
            let first = Self.problems(in: lines.withLock { $0.beforeStop } ?? []).first {
                !$0.hasPrefix("subprocess ")
            }
            if let first, first.wholeMatch(of: /pack [0-9a-f]+: does not exist/) != nil {
                throw RepositoryError.suspectedDamage(first)
            }
            throw RepositoryError.restic(.stopped, reason: reason)
        }
        let output = lines.withLock { $0.all }
        let problems = Self.problems(in: output)
        // The error count is no help: a missing repository or a wrong password counts as well.
        if exit.code == 1, ResticFailure.reason(in: output) == "repository contains errors" {
            // Without a connection it can say the same. Then this throws why.
            try open()
            let details = problems.filter { !$0.hasPrefix("subprocess ") }
            throw RepositoryError.damaged(details.first ?? "restic gave no details")
        }
        // Without its first files, restic cannot even begin to check.
        if exit.code == 1, let reason = ResticFailure.reason(in: problems + output),
            KnownCause(in: reason) == .damagedData
        {
            throw RepositoryError.damaged(reason)
        }
        try Self.throwIfFailed(exit, problems + output)
    }

    /// What `restic check` complains about. Unlike other commands, this one also wraps the messages of ssh in JSON.
    private static func problems(in output: [String]) -> [String] {
        output.compactMap { try? decoder.decode(CheckProblem.self, from: Data($0.utf8)) }
            .filter { $0.messageType == "error" }
            .map { $0.message.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    // MARK: - Running restic

    /// The folder with the repository, or nil if it is on a server.
    var folder: String? {
        let path = restic.repository.trimmingPrefix("local:")
        return restic.share == nil && path.hasPrefix("/") ? String(path) : nil
    }

    /// Whether the repository is in a folder that we can read but not change. restic would not say
    /// so, but keep trying for 15 minutes to create a lock there.
    var isReadOnly: Bool { writeRefusal != nil }

    /// Why nothing can be written if it ``isReadOnly``: `EROFS` for the whole disk, `EACCES` only for us.
    var writeRefusal: Int32? {
        // Our own process never opens anything there.
        if let share = restic.share {
            return share.isReadOnly(share.backupFolder + "/locks") ? EACCES : nil
        }
        guard let folder, access(folder + "/locks", W_OK) != 0 else { return nil }
        let code = errno
        return code == EROFS || code == EACCES ? code : nil
    }

    /// For long commands that only read. Where we cannot or must not write, we do without a lock.
    var lockArguments: [String] { !mayLock || isReadOnly ? ["--no-lock"] : [] }

    func output(
        _ arguments: [String], timeLimit: TimeInterval? = nil
    ) throws -> (exit: ResticRunner.Exit, lines: [String]) {
        let lines = Mutex<[String]>([])
        let exit = try exit(
            of: arguments, timeLimit: timeLimit,
            onLine: { line in lines.withLock { $0.append(line) } })
        return (exit, lines.withLock { $0 })
    }

    private func exit(
        of arguments: [String], timeLimit: TimeInterval?,
        onLine: @escaping @Sendable (String) -> Void
    ) throws -> ResticRunner.Exit {
        if let reason = shouldStop() { throw RepositoryError.restic(.stopped, reason: reason) }
        // Stands still while the Mac sleeps, or no long command would end in time on a laptop.
        let start = SuspendingClock.now
        var stopReason: String?
        let exit = try restic.run(
            arguments, onLine: onLine,
            shouldStop: {
                stopReason = shouldStop()
                if stopReason != nil { return stopReason }
                guard let timeLimit, start.duration(to: .now) >= .seconds(timeLimit) else {
                    return nil
                }
                return "no answer"
            })
        // It may have finished just before that.
        if let stopReason, exit.code != 0 {
            throw RepositoryError.restic(.stopped, reason: stopReason)
        }
        return exit
    }

    static func throwIfFailed(_ exit: ResticRunner.Exit, _ lines: [String]) throws {
        guard let failure = ResticFailure(exitCode: exit.code) else { return }
        let reason = ResticFailure.reason(in: lines)
        if exit.stopReason != nil { throw RepositoryError.noAnswer(reason: reason) }
        throw RepositoryError.restic(failure, reason: reason)
    }

    /// The output of a command. Throws if it fails.
    @discardableResult
    func run(_ arguments: [String], _ timeLimit: TimeInterval? = nil) throws -> [String] {
        let (exit, lines) = try output(arguments, timeLimit: timeLimit)
        try Self.throwIfFailed(exit, lines)
        return lines
    }

    private func list(_ selection: [String], _ limit: TimeInterval? = nil) throws -> [Snapshot] {
        // With the cache on this Mac, restic would not notice that a stored copy is damaged. Without a lock,
        // because another one must not make a good backup look as if it had failed.
        let lines = try run(
            ["snapshots", "--json", "--no-cache", "--no-lock"] + selection,
            limit ?? shortCommandLimit)
        // Warnings can come before or after the one line with the list.
        guard let list = lines.first(where: { $0.hasPrefix("[") }) else {
            throw RepositoryError.unexpectedOutput(lines.last ?? "")
        }
        do {
            return try Snapshot.list(fromJSON: list)
        } catch {
            throw RepositoryError.unexpectedOutput("\(error)")
        }
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    private struct TagChange: Decodable {
        var oldSnapshotId: String
        var newSnapshotId: String
    }

    private struct Statistics: Decodable {
        var totalSize: Int64
        var snapshotsCount: Int
    }

    private struct CheckProblem: Decodable {
        var messageType: String
        var message: String
    }
}

/// Why something could not be done with a repository.
public enum RepositoryError: DetailedError, Equatable {
    /// restic failed. The reason is its own explanation.
    case restic(ResticFailure, reason: String?)
    /// The time limit was reached. The reason is the last problem that restic mentioned.
    case noAnswer(reason: String?)
    /// Setup found a repository where it wanted to create one.
    case alreadyExists
    /// The check found problems.
    case damaged(String)
    /// The check was stopped, but had already missed a file.
    case suspectedDamage(String)
    /// A backup has a later date than the one that has just run.
    case laterBackup(Date)
    /// Space is short, but nothing may be removed for it yet.
    case noCompleteBackup
    /// Even without all the backups that may go, the others would not fit. None was removed for space.
    case tooLittleSpace
    /// Backups were removed for space, but there is hardly more than before.
    case spaceDidNotAppear
    /// restic reported success, but not what we need to know.
    case unexpectedOutput(String)

    /// For the user.
    public var description: String {
        switch self {
        case .restic(.noRepository, _):
            "Backfetch does not find your backups in their place any more. If the folder was moved or renamed, put it "
                + "back. If it was deleted, add a new backup location in Settings."
        case .restic(.locked, _):
            "Something else is using these backups right now, for example a restore. Your stored backups are still "
                + "there. Try again in a few minutes."
        case .restic(.wrongPassword, _):
            "The recovery key does not open the backups in this location. They were not changed. The right key is on "
                + "your recovery sheet: compare the two, or enter it again in Settings."
        case .restic(.stopped, _):
            "This was stopped before it was finished. Your stored backups are still there. Try again."
        case .restic(.other(let code), let reason):
            Explanation(restic: reason, exitCode: code).words
        case .noAnswer:
            // It can also be a check that took hours.
            knownCause?.words
                ?? "This took too long, so Backfetch ended it. \(Explanation.mayBeHarmed) Check that the "
                + "backup location is switched on and connected and that this Mac is online, then try again."
        case .alreadyExists:
            "There is already a backup in this folder. It was not changed. Enter another folder for the new "
                + "backups. To get files back from this one, click “Restore from an Existing Backup”."
        case .damaged: Status.damageWarning
        case .suspectedDamage:
            "The last check found signs of damage in your stored backups, but was stopped before it could finish. The files "
                + "on this Mac are not affected. Leave this Mac on until a backup has ended, and on Wi-Fi unless you back "
                + "up to a disk."
        case .laterBackup(let date):
            "One backup has the date \(Self.text(date)), which is later than the current one. The clock of "
                + "this Mac is or was wrong: compare it in System Settings under General > Date & Time.\n\nIf it is right "
                + "now, old backups will be removed again after that date."
        case .noCompleteBackup:
            "None is removed for space before there is a complete one. Make some space (on a server: raise the "
                + "size limit), then fix or leave out the files that the next backup names."
        case .tooLittleSpace:
            "Even without all that may be removed, there would be too little space for new ones. Leave out large "
                + "folders, or use a larger disk (on a server: a higher size limit).\n\nYou can also move other files "
                + "off the disk, but change nothing in the backup folder."
        case .spaceDidNotAppear:
            "Removing some did not free the expected space. \(FullDisk.moveOtherFiles)\n\n"
                + "\(FullDisk.deleteOtherFiles) Something else may hold on to the space, for example Time Machine if it uses the same disk."
        case .unexpectedOutput:
            "Backfetch got an unexpected answer from this backup location. \(Explanation.mayBeHarmed) "
                + "Try again.\n\nIf that does not help, ask for help and include the details."
        }
    }

    /// What restic said.
    public var details: String? {
        switch self {
        case .restic(.other(let code), let reason):
            Explanation(restic: reason, exitCode: code).details
        case .noAnswer(let reason): reason
        case .damaged(let detail), .suspectedDamage(let detail), .unexpectedOutput(let detail):
            detail
        case .restic, .alreadyExists, .laterBackup, .noCompleteBackup, .tooLittleSpace,
            .spaceDidNotAppear:
            nil
        }
    }

    /// Why, if restic said so clearly enough.
    var knownCause: KnownCause? {
        switch self {
        case .restic(.other, let reason?), .noAnswer(let reason?): KnownCause(in: reason)
        default: nil
        }
    }

    /// In local time, because the user compares it with the clock.
    private static func text(_ date: Date) -> String {
        date.formatted(
            Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
                .dateTimeSeparator(.space).time(includingFractionalSeconds: false))
    }
}
