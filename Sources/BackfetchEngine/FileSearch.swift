import BackfetchCore
import Foundation

/// Searching many backups for one file. Without locks, as all looking around.
extension Repository {
    /// Backups that are searched by one restic. It says nothing before its end, and starting it takes longer than
    /// searching these.
    private static let searchStep = 100

    /// The different versions of a file in these backups.
    ///
    /// - Parameters:
    ///   - path: a full path as in the backups. Under another name, the file is not found.
    ///   - onProgress: called after each step.
    func versions(
        of path: String, in snapshots: [Snapshot],
        onProgress: (SearchProgress) -> Void = { _ in }
    ) throws -> FileVersions {
        guard let path = ResticPattern.cleanAbsolutePath(path) else {
            throw RestoreError.invalidPath(path)
        }
        var copies: [FileCopy] = []
        var unsearched = 0
        for start in stride(from: 0, to: snapshots.count, by: Self.searchStep) {
            onProgress(SearchProgress(done: start, total: snapshots.count))
            let step = Array(snapshots[start...].prefix(Self.searchStep))
            let (found, failed) = try find(path, in: step)
            copies += found
            unsearched += failed
        }
        onProgress(SearchProgress(done: snapshots.count, total: snapshots.count))

        var contents: [String: [String]] = [:]
        let unclear = FileCopy.unclear(in: copies)
        for (index, copy) in unclear.enumerated() {
            onProgress(SearchProgress(done: index, total: unclear.count, isComparing: true))
            contents[copy.snapshot.id] = try content(of: copy)
        }
        return FileVersions(
            versions: FileCopy.versions(copies, contents: contents), unsearched: unsearched)
    }

    /// The file in each of these backups that has it, and how many could not be searched.
    private func find(
        _ path: String, in snapshots: [Snapshot]
    ) throws -> (copies: [FileCopy], unsearched: Int) {
        var searched = snapshots
        var isFirstTry = true
        while !searched.isEmpty {
            let (exit, lines) = try output(
                ["find", "--json", "--no-lock"] + searched.flatMap { ["--snapshot", $0.id] }
                    + ["--", ResticPattern.escape(path)],
                timeLimit: Self.browsingLimit)
            // restic reports a damaged backup in the middle of the list and goes on. If one was removed meanwhile,
            // it finds nothing at all. In both cases the others are searched without it.
            var bad = Set(
                lines.compactMap {
                    $0.wholeMatch(of: /\ \.\.\. which belongs to snapshot ([0-9a-f]+)/).map {
                        String($0.1)
                    }
                })
            if bad.isEmpty {
                do {
                    try Self.throwIfFailed(exit, lines)
                    guard let list = lines.first(where: { $0.hasPrefix("[") }) else {
                        throw RepositoryError.unexpectedOutput(lines.last ?? "")
                    }
                    let copies = try FileCopy.list(fromJSON: list, path: path, in: searched)
                    return (copies, snapshots.count - searched.count)
                } catch let error as DecodingError {
                    throw RepositoryError.unexpectedOutput("\(error)")
                } catch let error as RepositoryError {
                    guard case .restic(.other, _) = error else { throw error }
                    bad = Set(searched.map(\.id)).subtracting(try snapshotIDs())
                    if bad.isEmpty { throw error }
                }
            }
            // A disk that was pulled out and a clean-up look like damage too. Opened anew, the repository is gone,
            // or everything is found again.
            if isFirstTry {
                isFirstTry = false
                continue
            }
            let rest = searched.filter { !bad.contains($0.id) }
            guard rest.count < searched.count else {
                throw RepositoryError.unexpectedOutput(lines.last ?? "")
            }
            searched = rest
        }
        return ([], snapshots.count)
    }

    /// What the file consists of. Nil if that part of the backup is damaged.
    private func content(of copy: FileCopy) throws -> [String]? {
        let folder = (copy.file.path as NSString).deletingLastPathComponent
        let (exit, lines) = try output(
            ["cat", "--no-lock", "tree", "\(copy.snapshot.id):\(folder)"],
            timeLimit: Self.browsingLimit)
        do {
            try Self.throwIfFailed(exit, lines)
        } catch RepositoryError.restic(.other, _) {
            // Throws if the destination is gone.
            _ = try snapshotIDs()
            return nil
        }
        return lines.first { $0.hasPrefix("{") }.flatMap(copy.content(inTree:))
    }
}
