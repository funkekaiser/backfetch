import Darwin
import Foundation
import Synchronization

/// Opens every source before a backup, so that a question of macOS that nobody answers is noticed at once.
/// Until it is answered, whoever opens the folder is held up.
///
/// Only that a folder answers counts. If macOS refuses it, the backup goes on, and restic reports it.
enum FolderCheck {
    /// Throws ``UnansweredFolders`` if some of them do not answer in time.
    ///
    /// - Parameters:
    ///   - limit: in seconds, not counting sleep.
    ///   - shouldStop: asked about once a second.
    static func run(
        _ folders: [String], system: FileSystem, limit: TimeInterval, shouldStop: () -> String?
    ) throws {
        let silent = Mutex(Set(folders))
        let group = DispatchGroup()
        for folder in folders {
            group.enter()
            // One thread for each, because one that is held up cannot be ended.
            Thread.detachNewThread {
                // An error is an answer too.
                try? DownloadPolicy.withoutDownloads { open(folder, system) }
                silent.withLock { _ = $0.remove(folder) }
                group.leave()
            }
        }
        let start = SuspendingClock.now
        while group.wait(timeout: .now() + min(1, limit)) == .timedOut {
            if let reason = shouldStop() {
                throw RepositoryError.restic(.stopped, reason: reason)
            }
            if start.duration(to: .now) >= .seconds(limit) {
                let paths = silent.withLock { silent in folders.filter(silent.contains) }
                if !paths.isEmpty { throw UnansweredFolders(paths: paths) }
            }
        }
    }

    /// The first entry is enough. A very large folder could take longer than the limit.
    private static func open(_ folder: String, _ system: FileSystem) {
        let descriptor = system.openFolder(folder)
        guard descriptor >= 0 else { return }
        guard let stream = fdopendir(descriptor) else {
            close(descriptor)
            return
        }
        _ = system.nextEntry(stream)
        closedir(stream)
    }
}

/// macOS neither opened nor refused these folders.
struct UnansweredFolders: Error, Equatable, CustomStringConvertible {
    var paths: [String]

    /// For the user.
    var description: String {
        let names = paths.map { "“\($0)”" }.joined(separator: ", ")
        return
            "No answer when opening \(names). macOS may be asking whether Backfetch may have access. "
            + "Answer that question, or decide in System Settings under Privacy & Security. If the folder "
            + "is on another disk or a server, check the connection."
    }
}
