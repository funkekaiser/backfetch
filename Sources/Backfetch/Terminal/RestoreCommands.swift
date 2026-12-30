import ArgumentParser
import BackfetchCore
import BackfetchEngine
import Foundation

struct SnapshotsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "snapshots", abstract: "List your backups, newest first.")

    @OptionGroup var from: DestinationOption

    func run() async throws {
        let snapshots = try await from.destination().readableSnapshots()
        if snapshots.isEmpty { print("There are no backups yet.") }
        for snapshot in snapshots { print(snapshot.line) }
    }
}

struct RestoreCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "restore", abstract: "Get files and folders back from a backup.",
        discussion:
            "They are put into a new folder, so nothing on your Mac is overwritten. macOS first asks for Touch ID or the "
            + "password of this Mac. \(OwnerCheck.withoutScreen)")

    @Argument(help: "The files and folders, with the path that they had.") var paths: [String]
    @Option(help: "A new folder for the restored files. It must not exist yet.") var into: String
    @Option(
        help:
            "The backup, by the start of its ID in “backfetch snapshots”. Otherwise the newest one."
    )
    var backup: String?
    @OptionGroup var from: DestinationOption

    func run() async throws {
        let destination = try await from.destination()
        let snapshot = try Self.choose(backup, from: try await destination.readableSnapshots())
        print("Restoring from this backup: \(snapshot.line)")
        try await Live.confirmRestore()
        let target = URL(filePath: Self.fullPath(into))
        // Whoever ends it with Ctrl-C reads nothing more.
        print(
            "Until it is finished, the files are in: \(shown(RestoreResult.unfinished(target).path, home: Live.home))"
        )
        let asked = paths.map(Self.fullPath)
        let result: RestoreResult
        do {
            result = try await destination.restore(
                asked, from: snapshot.id, into: target, onProgress: Self.show)
        } catch let error as RestoreError {
            if case .notInSnapshot = error { throw PerhapsMisspelled(error: error) }
            throw error
        }
        let folder = shown(result.location(for: target).path, home: Live.home)
        switch result {
        case .complete:
            print("Everything is restored: \(folder)")
            if !snapshot.isComplete {
                print(
                    "But this backup may have gaps. If something is missing, look in another one.")
            }
        case .incomplete(let missed, let reason):
            print("What there is: \(folder)")
            for item in missed {
                print(
                    shown(
                        "Missing or damaged: \(onOneLine(item.path)). \(item.restoreExplanation)",
                        home: Live.home))
            }
            // Without a reason, nothing went wrong, and these are not in the backup.
            if reason == nil, missed.contains(where: { asked.contains($0.path) }) {
                print(PerhapsMisspelled.advice)
            }
            if let why = result.explanation { print(shown(why.full, home: Live.home)) }
            throw ExitCode.failure
        }
    }

    /// - Parameter start: of the ID, or nil for the newest backup.
    static func choose(_ start: String?, from newestFirst: [Snapshot]) throws -> Snapshot {
        guard let start else {
            guard let newest = newestFirst.first else {
                throw ValidationError("There are no backups yet.")
            }
            return newest
        }
        let found = newestFirst.filter { !start.isEmpty && $0.id.hasPrefix(start) }
        guard let snapshot = found.first, found.count == 1 else {
            throw ValidationError(
                found.isEmpty
                    ? "There is no backup “\(start)”. See “backfetch snapshots”."
                    : "Several backups begin with “\(start)”. Enter more of the ID.")
        }
        return snapshot
    }

    private static func fullPath(_ path: String) -> String {
        path.hasPrefix("/") ? path : FileManager.default.currentDirectoryPath + "/" + path
    }

    /// Only for somebody who is watching, not in a file.
    private static func show(_ progress: RestoreProgress) {
        guard isatty(STDERR_FILENO) == 1 else { return }
        fputs("\(progress.filesDone) of \(progress.totalFiles) files\r", stderr)
    }
}

/// macOS takes some names for the same that restic does not, such as “ü” stored as one letter and as two. In the
/// windows, all names come from the backup.
private struct PerhapsMisspelled: Error, CustomStringConvertible {
    var error: RestoreError
    var description: String { "\(error) \(Self.advice)" }

    static let advice =
        "A name has to be spelled exactly as in the backup. Two names with accents can look the same and still differ. “Restore…” in the Backfetch menu shows all names."
}

extension LiveDestination {
    /// Those that can be read. Says so if there are others, or if a check has found damage, which the label of a
    /// backup does not show.
    fileprivate func readableSnapshots() async throws -> [Snapshot] {
        // Not from the situation: that is about the whole destination, and an unreadable status must not stop this.
        if (try? store.read(Status.self, from: FileName.status))?.damage != nil {
            fputs("\(Status.damageWarning)\n", stderr)
        }
        do {
            return try await snapshots()
        } catch let problem as UnreadableBackups where !problem.others.isEmpty {
            fputs("\(problem)\n", stderr)
            return problem.others
        }
    }
}

extension Snapshot {
    /// One line for a list, in local time.
    fileprivate var line: String {
        let time = time.formatted(
            Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
                .dateTimeSeparator(.space).time(includingFractionalSeconds: false))
        return "\(id.prefix(8))  \(time)  \(isComplete ? "complete" : "may have gaps")"
    }
}
