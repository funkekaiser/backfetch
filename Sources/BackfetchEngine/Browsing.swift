import BackfetchCore
import Foundation

/// Looking into backups. Without locks, so that nothing is left behind and a backup is never in the way.
extension Repository {
    /// In seconds. Enough for a slow server, because the user can cancel.
    private static let browsingLimit: TimeInterval = 30 * 60

    /// What is directly in a folder of a snapshot, sorted by name.
    func files(in snapshotID: String, folder: String) throws -> [BackedUpItem] {
        guard let folder = ResticPattern.cleanAbsolutePath(folder) else {
            throw RestoreError.invalidPath(folder)
        }
        let (exit, lines) = try output(
            ["ls", "--json", "--no-lock", "--", snapshotID, folder], timeLimit: Self.browsingLimit)
        try Self.throwIfFailed(exit, lines)
        let items: [BackedUpItem]
        do {
            items = try lines.compactMap { try BackedUpItem(line: $0) }
        } catch {
            throw RepositoryError.unexpectedOutput("\(error)")
        }
        // restic lists the folder itself too, and nothing at all if it is not there.
        guard folder == "/" || !items.isEmpty else { throw RestoreError.notInSnapshot([folder]) }
        return items.filter { $0.isDirectly(in: folder) }
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }

    /// The versions of one file, as described for ``Backend/versions(of:)``.
    func versions(of path: String) throws -> [FileVersion] {
        guard let path = ResticPattern.cleanAbsolutePath(path) else {
            throw RestoreError.invalidPath(path)
        }
        let snapshots = try snapshots().filter(\.isOurs)
        let (exit, lines) = try output(
            ["find", "--json", "--no-lock", "--", ResticPattern.escape(path)],
            timeLimit: Self.browsingLimit)
        try Self.throwIfFailed(exit, lines)
        // restic goes on without a backup that it cannot read, and still exits with 0. The list would have a gap
        // that nobody is told about.
        guard !lines.contains(where: { $0.contains("Unable to load tree") }) else {
            throw RepositoryError.restic(
                .other(exit.code),
                reason: "A backup cannot be read, so versions could be missing from the list.")
        }
        // Warnings can come before or after the one line with the list.
        guard let list = lines.first(where: { $0.hasPrefix("[") }) else {
            throw RepositoryError.unexpectedOutput(lines.last ?? "")
        }
        do {
            return FileVersion.distinct(
                try FileVersion.list(fromJSON: list, path: path, snapshots: snapshots))
        } catch {
            throw RepositoryError.unexpectedOutput("\(error)")
        }
    }
}
