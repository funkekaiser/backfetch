import BackfetchCore
import Foundation

extension Repository {
    /// Restores files and folders from one snapshot into a new folder.
    ///
    /// They keep their full path inside that folder, so two files with the same name cannot get in
    /// each other's way. Throws if nothing was restored, and then leaves no folder behind.
    ///
    /// The folder gets its name at the end. Until then, and for good if the restore is stopped or cut short, it
    /// is called ``RestoreResult/unfinished(_:)``, because the last files in it can be cut off.
    ///
    /// - Parameters:
    ///   - paths: absolute paths, spelled as in the snapshot. A folder includes its contents.
    ///   - snapshotID: the full ID.
    ///   - folder: must not exist yet, but the folder it is in must.
    public func restore(
        _ paths: [String], from snapshotID: String, into folder: URL
    ) throws -> RestoreResult {
        // Without any path, restic would restore everything.
        guard !paths.isEmpty else { throw RestoreError.nothingRequested }
        let paths = try paths.map { path in
            guard let clean = ResticPattern.cleanAbsolutePath(path) else {
                throw RestoreError.invalidPath(path)
            }
            return clean
        }
        // A check that was cut short, for example by a power cut, leaves a lock that would stop the restore.
        // Locks in use stay. If this fails, the restore may still work, and otherwise says why.
        if lockArguments.isEmpty { try? unlockStale() }
        try confirm(snapshotID: snapshotID)

        return try Self.withPatternFile(for: paths, in: FileManager.default.temporaryDirectory) {
            try restore(paths, from: snapshotID, into: folder, includeFile: $0)
        }
    }

    private func restore(
        _ paths: [String], from snapshotID: String, into folder: URL, includeFile: URL
    ) throws -> RestoreResult {
        let final = folder.absoluteURL.path
        var existing = stat()
        guard lstat(final, &existing) != 0 else { throw RestoreError.folderExists(final) }
        // mkdir fails if there is anything with this name, so no other check is needed.
        let target = RestoreResult.unfinished(folder).absoluteURL.path
        guard mkdir(target, 0o700) == 0 else {
            let failure = POSIXFailure("mkdir")
            throw failure.code == EEXIST ? RestoreError.folderExists(target) : failure
        }
        do {
            let (exit, lines) = try output(
                lockArguments
                    + ResticArguments.restore(
                        snapshotID: snapshotID, includeFile: includeFile.path, target: target))
            // rmdir only removes an empty folder, so if it works, nothing was restored.
            if rmdir(target) == 0 {
                try Self.throwIfFailed(exit, lines)
                throw RestoreError.notInSnapshot(paths)
            }
            let result = RestoreResult(
                lines: lines, exitCode: exit.code, target: target,
                absent: paths.filter { !Self.isRestored($0, in: target) })
            // Fails if there is something with this name by now, unless it is an empty folder.
            guard rename(target, final) == 0 else { throw POSIXFailure("rename") }
            return result
        } catch {
            rmdir(target)
            throw error
        }
    }

    /// Compares the name as it is stored, because most Mac disks also find "FOTOS" if there is
    /// only "Fotos". Does not follow a link.
    private static func isRestored(_ path: String, in target: String) -> Bool {
        let stored = try? URL(filePath: target + path).resourceValues(forKeys: [.canonicalPathKey])
        guard let stored = stored?.canonicalPath else { return false }
        return path == "/" || stored.hasSuffix(path)
    }
}

/// Why a restore did not start or restored nothing.
public enum RestoreError: Error, Equatable, CustomStringConvertible {
    /// The list of paths was empty.
    case nothingRequested
    /// Not an absolute path, or it contains `.` or `..`.
    case invalidPath(String)
    /// There is already something with the name of the new folder.
    case folderExists(String)
    /// A check or `prune` locks the repository for all others.
    case beingChecked
    /// The snapshot contains none of these.
    case notInSnapshot([String])

    /// For the user.
    public var description: String {
        switch self {
        case .nothingRequested:
            "Choose at least one file or folder to restore."
        case .invalidPath(let path):
            "\(path) is not a full path. It has to start with / and must not contain . or .. parts."
        case .folderExists(let path):
            "\(path) already exists. Choose a new folder, so that nothing is overwritten."
        case .beingChecked:
            "Backfetch is checking or tidying up your backups right now. Wait until that is done, or stop it "
                + "in the menu."
        case .notInSnapshot(let paths):
            "Not in this snapshot: " + paths.joined(separator: ", ")
        }
    }
}
