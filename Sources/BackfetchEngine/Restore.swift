import BackfetchCore
import Foundation
import Synchronization

extension Repository {
    /// Restores files and folders from one snapshot into a new folder.
    ///
    /// They keep their full path inside that folder, so two files with the same name cannot get in
    /// each other's way. Throws if nothing was restored, and then leaves no folder behind.
    ///
    /// The folder gets its name at the end. Until then, and for good if the restore is stopped or cut short, it
    /// is called ``RestoreResult/unfinished(_:)``, because the last files in it can be cut off. If something is missing,
    /// it becomes ``RestoreResult/withGaps(_:)``. ``RestoreResult/location(for:)`` says which.
    ///
    /// Ends with ``RestoreError/notEnoughSpace(missing:isOnThisMac:folder:)`` as soon as it is known that the files do not fit.
    ///
    /// - Parameters:
    ///   - paths: absolute paths, spelled as in the snapshot. A folder includes its contents.
    ///   - snapshotID: the full ID.
    ///   - folder: must not exist yet, but the folder it is in must.
    package func restore(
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
        for name in [folder, RestoreResult.withGaps(folder)].map(\.absoluteURL.path) {
            var existing = stat()
            guard lstat(name, &existing) != 0 else { throw RestoreError.folderExists(name) }
        }
        // mkdir fails if there is anything with this name, so no other check is needed.
        let target = RestoreResult.unfinished(folder).absoluteURL.path
        guard mkdir(target, 0o700) == 0 else {
            let failure = POSIXFailure("mkdir")
            throw failure.code == EEXIST
                ? RestoreError.folderExists(target) as any Error
                : RestoreFolderProblem.notMade(failure, in: folder.deletingLastPathComponent())
        }
        let room = RoomForRestore(in: target, measure: spaceForRestore)
        var repository = self
        repository.restic.onOutput = { [onOutput = restic.onOutput] line in
            onOutput(line)
            if let progress = RestoreProgress(line: line) { room.expect(progress.totalBytes) }
        }
        repository.shouldStop = { [shouldStop] in shouldStop() ?? room.reasonToStop() }
        do {
            // Before the restore, because restic takes all the space of a file as soon as it makes it, and says only
            // later how large everything is.
            if room.isKnown {
                room.expect(
                    try total(ofRestoring: snapshotID, includeFile: includeFile.path, to: target))
            }
            // From here on, it can also be stopped for lack of space, also before it begins.
            let (exit, lines) = try repository.output(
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
            guard rename(target, result.location(for: folder).absoluteURL.path) == 0 else {
                throw RestoreFolderProblem.notRenamed(POSIXFailure("rename"), target, result)
            }
            return result
        } catch {
            let isEmpty = rmdir(target) == 0
            guard let missing = room.missing else { throw error }
            throw RestoreError.notEnoughSpace(
                missing: missing, isOnThisMac: room.isOnThisMac,
                folder: isEmpty ? nil : RestoreResult.unfinished(folder))
        }
    }

    /// How large everything is together. If restic cannot tell, that is no reason to stop: the restore then says why.
    private func total(
        ofRestoring snapshotID: String, includeFile: String, to target: String
    ) throws -> Int64 {
        var repository = self
        repository.restic.onOutput = { _ in }
        // Without a lock, because it only calculates. If something is missing for that, the restore has a lock and says so.
        let (_, lines) = try repository.output(
            ["--no-lock"]
                + ResticArguments.restore(
                    snapshotID: snapshotID, includeFile: includeFile, target: target, isDryRun: true
                ))
        return RestoreProgress.totalBytes(ofDryRun: lines) ?? 0
    }

    /// Compares the name as it is stored, because most Mac disks also find "FOTOS" if there is
    /// only "Fotos". Does not follow a link.
    private static func isRestored(_ path: String, in target: String) -> Bool {
        let stored = try? URL(filePath: target + path).resourceValues(forKeys: [.canonicalPathKey])
        guard let stored = stored?.canonicalPath else { return false }
        return path == "/" || stored.hasSuffix(path)
    }
}

/// Watches whether what restic is about to restore fits into the folder. See ``RestoreSpace``.
private final class RoomForRestore: Sendable {
    private let folder: String
    private let measure: @Sendable (String) -> RestoreSpace?
    /// Measured before restic writes anything.
    private let before: RestoreSpace?
    private let state = Mutex<(total: Int64, missing: Int64?)>((0, nil))

    init(in folder: String, measure: @escaping @Sendable (String) -> RestoreSpace?) {
        self.folder = folder
        self.measure = measure
        before = measure(folder)
    }

    /// Whether the free space could be measured.
    var isKnown: Bool { before != nil }
    var isOnThisMac: Bool { before?.isOnThisMac == true }
    /// How many bytes too few there were when it was stopped for that.
    var missing: Int64? { state.withLock { $0.missing } }

    /// So many bytes will be restored.
    func expect(_ total: Int64) {
        state.withLock { $0.total = max($0.total, total) }
    }

    func reasonToStop() -> String? {
        guard let before else { return nil }
        // On another disk, what is free later does not count. Not asked, because a network drive may not answer.
        let now = before.isOnThisMac ? measure(folder) ?? before : before
        return state.withLock {
            $0.missing = before.missing(for: $0.total, now: now)
            return $0.missing == nil ? nil : "not enough space"
        }
    }
}

/// Something about the new folder did not work.
enum RestoreFolderProblem: DetailedError {
    /// Nothing was restored.
    case notMade(POSIXFailure, in: URL)
    /// The restore has ended, but the folder has the name of an unfinished one.
    case notRenamed(POSIXFailure, String, RestoreResult)

    var description: String {
        switch self {
        case .notMade(let failure, let place):
            "Backfetch cannot make a new folder in “\(place.path)”"
                + (failure.code == ENOSPC ? ", because the disk is full" : "")
                + ". Nothing was restored, and your backups were not changed. "
                + (failure.code == ENOSPC
                    ? "Free up some space, or choose a folder on another disk."
                    : "Choose another place, for example your desktop.")
        case .notRenamed(_, let folder, .complete):
            "Everything is restored and in “\(folder)”. Only its final name could not be given to that folder: you can "
                + "rename it yourself. Your backups were not changed."
        case .notRenamed(_, let folder, .incomplete):
            "Not everything could be restored, and what is in “\(folder)” can be damaged. Your backups were not "
                + "changed. Try again, with another new folder."
        }
    }

    var details: String? {
        switch self {
        case .notMade(let failure, _): failure.words
        case .notRenamed(let failure, _, let result):
            [failure.words, result.explanation?.details].compactMap { $0 }.joined(separator: "\n")
        }
    }
}
