import BackfetchCore
import Darwin
import Foundation

/// Which folder on a disk can be used for backups.
extension Setup {
    /// Creates the folder if it is not there, and removes it again if it is refused.
    func checkedOrNew(
        _ folder: URL, shouldStop: () -> String?
    ) throws -> Destination.Folder {
        // First, because opening it can make macOS ask, and a disk can hang.
        try questions.check(folder.deletingLastPathComponent().path, shouldStop: shouldStop)
        let isNew = mkdir(folder.path, 0o700) == 0
        if !isNew, errno != EEXIST {
            let failure = POSIXFailure("mkdir")
            throw failure.code == ENOENT ? SetupProblem.diskIsGone : SetupProblem.noAccess(failure)
        }
        do {
            return try checked(folder, isForNewBackups: true, shouldStop: shouldStop)
        } catch {
            // Only removes an empty folder.
            if isNew { rmdir(folder.path) }
            throw error
        }
    }

    /// Refuses a folder that could not be used, or that no backup would find again.
    func checked(
        _ folder: URL, isForNewBackups: Bool, shouldStop: () -> String?
    ) throws -> Destination.Folder {
        try questions.check(folder.path, shouldStop: shouldStop)
        do {
            guard try !Self.isLeftOverMountPoint(folder) else {
                throw SetupProblem.diskIsGone
            }
            let destination = try Volumes.destination(
                for: folder, isForNewBackups: isForNewBackups)
            guard isForNewBackups else { return destination }
            guard access(folder.path, W_OK) == 0 else { throw SetupProblem.notWritable }
            try refuseDiskInUse(folder)
            try Volumes.refuseFolder(inHome: URL(filePath: installation.home), for: folder)
            try Volumes.refuseFolder(inBackup: folder)
            // Now, because creating the repository could stop halfway, and nobody could use that folder again.
            if Volumes.space(at: folder.path)?.isBelowMargin == true {
                throw SetupProblem.diskIsFull()
            }
            return destination
        } catch let failure as POSIXFailure {
            throw SetupProblem.noAccess(failure)
        }
    }

    /// Whether this is an ordinary folder on the startup disk where another disk used to be. A backup there would
    /// fill the startup disk.
    ///
    /// - Parameter mounts: where macOS shows other disks.
    static func isLeftOverMountPoint(_ folder: URL, mounts: String = "/Volumes") throws -> Bool {
        let path = try Volumes.realPath(of: folder)
        return try path.hasPrefix(Volumes.realPath(of: URL(filePath: mounts)) + "/")
            && Volumes.areOnSameVolume(path, mounts)
    }
}
