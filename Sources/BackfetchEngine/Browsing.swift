import BackfetchCore
import Foundation

/// Looking into backups. Without locks, so that nothing is left behind and a backup is never in the way.
extension Repository {
    /// In seconds. Enough for a slow server, because the user can cancel.
    static let browsingLimit: TimeInterval = 30 * 60

    /// What is directly in a folder of a snapshot, sorted by name.
    func files(
        in snapshotID: String, folder: String, timeLimit: TimeInterval = browsingLimit
    ) throws -> [BackedUpItem] {
        guard let folder = ResticPattern.cleanAbsolutePath(folder) else {
            throw RestoreError.invalidPath(folder)
        }
        let (exit, lines) = try output(
            ["ls", "--json", "--no-lock", "--", snapshotID, folder], timeLimit: timeLimit)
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
}
