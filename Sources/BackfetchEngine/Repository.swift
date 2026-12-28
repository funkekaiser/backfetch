import BackfetchCore
import Foundation
import Synchronization

/// Everything that is done with a repository, except for the backup itself. All calls block.
public struct Repository: Sendable {
    /// Starts restic for this repository.
    public var restic: ResticRunner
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
    var mayLock = true

    /// Creates a value. Nothing is started yet.
    public init(restic: ResticRunner) {
        self.restic = restic
    }

    /// Checks that the repository can be reached and that the password fits.
    ///
    /// - Parameter timeLimit: restic tries again for up to 15 minutes, which is too long to wait.
    /// - Returns: the ID of the repository, which stays the same for its whole life.
    @discardableResult
    public func open(timeLimit: TimeInterval = 30) throws -> String {
        var impatient = self
        impatient.restic.gracePeriod = min(restic.gracePeriod, 2)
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

    /// Creates the repository and returns its ID. Only for setup: during a backup, a missing
    /// repository means that something is wrong, such as a disk that is not connected.
    public func create() throws -> String {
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
    public func unlockStale() throws {
        try run(["unlock"], shortCommandLimit)
    }

    /// All snapshots, including those that Backfetch did not make. Throws if one is damaged.
    public func snapshots() throws -> [Snapshot] {
        try list([])
    }

    /// Reads a snapshot back from the repository, and throws if it is not there.
    ///
    /// - Parameter id: the full ID. Abbreviations and "latest" are refused.
    @discardableResult
    public func confirm(snapshotID id: String) throws -> Snapshot {
        let found = try list(["--", id])
        guard let snapshot = found.first, found.count == 1, snapshot.id == id else {
            throw RepositoryError.unexpectedOutput("There is no snapshot with the ID \(id).")
        }
        return snapshot
    }

    /// All snapshots that can be read, for choosing a parent, and whether there are others. A damaged one must
    /// not stop new backups.
    func readableSnapshots() throws -> (snapshots: [Snapshot], areSomeUnreadable: Bool) {
        do {
            return (try snapshots(), false)
        } catch RepositoryError.restic(.other, _), RepositoryError.unexpectedOutput,
            RepositoryError.noAnswer
        {
            // Probably one of them is damaged. restic then shows none, or tries for 15 minutes to read
            // it. So they are read one by one. If the destination is gone, this fails as well.
        }
        let ids = try run(["list", "snapshots", "--no-cache", "--no-lock"], shortCommandLimit)
            .filter { $0.wholeMatch(of: /[0-9a-f]{64}/) != nil }
        let found = try ids.flatMap { id in
            do {
                return try list(["--", id], min(30, shortCommandLimit))
            } catch RepositoryError.restic(.other, _), RepositoryError.unexpectedOutput,
                RepositoryError.noAnswer
            {
                return []
            }
        }
        return (found, found.count < ids.count)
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
                description: "Backfetch could not write a temporary file on this Mac. "
                    + error.localizedDescription)
        }
        return try body(file)
    }

    /// Adds tags to a snapshot, all of them in one step.
    ///
    /// - Returns: the new ID of the snapshot. The old one is gone.
    @discardableResult
    func label(snapshotID id: String, with tags: [String]) throws -> String {
        let lines = try run(
            ["tag", "--json", "--add", tags.joined(separator: ","), "--", id], shortCommandLimit)
        let changes = lines.compactMap {
            try? Self.decoder.decode(TagChange.self, from: Data($0.utf8))
        }
        guard let change = changes.first(where: { $0.oldSnapshotId == id }),
            Set(tags).isSubset(of: try confirm(snapshotID: change.newSnapshotId).tags)
        else { throw RepositoryError.unexpectedOutput(lines.last ?? "") }
        return change.newSnapshotId
    }

    /// Checks the repository, removes old backups and frees their space. This is the only place in Backfetch
    /// that removes backups, and it stops at the first problem.
    ///
    /// - Parameters:
    ///   - newest: the time of the backup that has just run. If another one has a later date, the clock is or
    ///     was wrong, and dates do not say what is old.
    ///   - part: see ``check(part:)``.
    ///   - onCleanCheck: called before anything is removed, which can take hours.
    func tidyUp(newest: Date, part: String, onCleanCheck: () throws -> Void) throws {
        try check(part: part)
        try onCleanCheck()
        let snapshots = try snapshots()
        let later = snapshots.filter { $0.isOurs && $0.time > newest }
        if let last = later.map(\.time).max() { throw RepositoryError.laterBackup(last) }
        try remove(reducedParents: Snapshot.leftovers(in: snapshots))
        try run(Retention.forgetArguments, longCommandLimit)
        try prune()
    }

    /// Frees the space of data that no snapshot uses: what removed snapshots and failed backups left
    /// behind. Never removes a snapshot. Not done with `forget --prune`, which does nothing if it removes no
    /// snapshot.
    func prune() throws {
        try run(["prune"], longCommandLimit)
    }

    /// Checks that the repository is consistent, that no data file is missing, and that one part of the
    /// data can still be read. If it was stopped or took too long, it throws.
    ///
    /// A connection that breaks during the check can look like damage. So damage only counts if a
    /// second check finds some too, and if the repository could be opened after each of them. If it does not,
    /// the check still was not clean: a disk that begins to fail looks the same.
    ///
    /// - Parameter part: from ``Destination/checkPart(cleanChecks:)``.
    public func check(part: String) throws {
        guard let first = try findDamage(part: part) else { return }
        try open()
        guard let second = try findDamage(part: part) else {
            throw RepositoryError.foundOnlyOnce(first)
        }
        try open()
        throw RepositoryError.damaged(second)
    }

    /// One check. Returns the first problem, or nil if there is none.
    private func findDamage(part: String) throws -> String? {
        let (exit, output) = try output(
            lockArguments + ["check", "--json", "--read-data-subset", part],
            timeLimit: longCommandLimit)
        // Unlike other commands, this one also wraps the messages of ssh in JSON.
        let problems = output.compactMap {
            try? Self.decoder.decode(CheckProblem.self, from: Data($0.utf8))
        }
        .filter { $0.messageType == "error" }
        .map { $0.message.trimmingCharacters(in: .whitespacesAndNewlines) }
        let lines = problems + output
        // The error count is no help: a missing repository or a wrong password counts as well.
        if exit.code == 1, ResticFailure.reason(in: output) == "repository contains errors" {
            let details = problems.filter { !$0.hasPrefix("subprocess ") }
            return details.first ?? "restic gave no details"
        }
        try Self.throwIfFailed(exit, lines)
        return nil
    }

    // MARK: - Running restic

    /// Whether the repository is in a folder that we can read but not change. restic would not say
    /// so, but keep trying for 15 minutes to create a lock there.
    var isReadOnly: Bool {
        let folder = restic.repository.trimmingPrefix("local:")
        guard folder.hasPrefix("/"), access(folder + "/locks", W_OK) != 0 else { return false }
        return errno == EROFS || errno == EACCES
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

    @discardableResult
    private func run(_ arguments: [String], _ timeLimit: TimeInterval? = nil) throws -> [String] {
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

    private struct CheckProblem: Decodable {
        var messageType: String
        var message: String
    }
}

/// Why something could not be done with a repository.
public enum RepositoryError: Error, Equatable, CustomStringConvertible {
    /// restic failed. The reason is its own explanation.
    case restic(ResticFailure, reason: String?)
    /// The time limit was reached. The reason is the last problem that restic mentioned.
    case noAnswer(reason: String?)
    /// Setup found a repository where it wanted to create one.
    case alreadyExists
    /// The check found problems, twice.
    case damaged(String)
    /// The check found a problem, but a second one right after it did not.
    case foundOnlyOnce(String)
    /// A backup has a later date than the one that has just run.
    case laterBackup(Date)
    /// restic reported success, but not what we need to know.
    case unexpectedOutput(String)

    /// For the user.
    public var description: String {
        switch self {
        case .restic(.noRepository, _):
            "The backup folder is no longer in its place. If it was moved or renamed, put it back."
        case .restic(.locked, _):
            "Another program is using the backup right now. Try again later."
        case .restic(.wrongPassword, _):
            "The recovery key does not fit this backup."
        case .restic(.stopped, _):
            "The operation was stopped before it finished."
        case .restic(.other(let code), let reason):
            "The backup destination reported a problem: \(reason ?? "restic exit code \(code)")"
        case .noAnswer(let reason):
            "The backup destination did not answer in time."
                + (reason.map { " Last problem: \($0)" } ?? "")
        case .alreadyExists:
            "There is already a backup in this folder. It was not changed. Enter another folder for the new "
                + "backups. To get files back from this one, click “Restore from an Existing Backup”."
        case .damaged(let detail):
            "The check found problems in the backup: \(detail)"
        case .foundOnlyOnce(let detail):
            "The check found a problem that was gone a moment later. The connection may have been lost, or "
                + "the disk may be starting to fail: \(detail)"
        case .laterBackup(let date):
            "One backup has the date \(Self.text(date)), which is later than the current one. The clock of "
                + "this Mac is or was wrong. If it is right now, old backups will be removed again after "
                + "that date."
        case .unexpectedOutput(let detail):
            "restic gave an unexpected answer: \(detail)"
        }
    }

    /// In local time, because the user compares it with the clock.
    private static func text(_ date: Date) -> String {
        date.formatted(
            Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
                .dateTimeSeparator(.space).time(includingFractionalSeconds: false))
    }
}
