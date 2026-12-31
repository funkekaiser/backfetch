import BackfetchCore
import Darwin
import Foundation
import Synchronization

/// Opens the folders that macOS protects, one after the other, so that it asks its questions during setup.
///
/// Which ones it protects is not documented completely. So this opens every folder at the top of the home folder,
/// and one level more where macOS is known to protect single folders. The scan before each backup looks at all
/// the others.
struct FolderQuestions {
    /// The full path of the home folder.
    var home: String
    var system = FileSystem.real
    /// How many seconds the user has to answer each question, not counting sleep.
    var limit: TimeInterval = 60

    /// In the order in which they were opened. What is left out of every backup is not opened either.
    func ask(
        _ parts: Set<Selection.Part>, shouldStop: () -> String?
    ) throws -> [FolderAccess] {
        let library = "\(home)/Library"
        // The media libraries, the iCloud folders of apps, and the data of apps.
        let deeper =
            [home, library, "\(home)/\(ICloudFolder.all)"]
            // Only reached with the data of apps. macOS can refuse each one of these alone.
            + ["Containers", "Group Containers"].map { "\(library)/\($0)" }
            + ["Movies", "Music", "Pictures"].map { "\(home)/\($0)" }
        let exclusions = DefaultExclusion.all(home: home).map(\.exclusion)

        var result: [FolderAccess] = []
        var waiting = [home]
        while let path = waiting.popLast() {
            let isDeeper = deeper.contains(path)
            guard
                let (answer, folders) = try open(
                    path, isListed: isDeeper, shouldStop: shouldStop)
            else { continue }
            result.append(FolderAccess(path: path, answer: answer))
            let next = folders.filter {
                path != library || parts.contains(.appData) || $0 == ICloudFolder.name
            }
            .map { "\(path)/\($0)" }
            .filter { folder in !exclusions.contains { $0.matches(folder) } }
            if isDeeper { waiting += next.sorted(by: >) }
        }
        return result
    }

    /// Throws ``UnansweredFolder`` if this folder does not answer in time, because then whoever opens it is held up. Also
    /// a refusal is an answer. Before a backup, ``ICloudScan`` notices the same.
    ///
    /// - Parameter shouldStop: asked about once a second.
    func check(_ path: String, shouldStop: () -> String?) throws {
        if try open(path, isListed: false, shouldStop: shouldStop)?.answer == .unanswered {
            throw UnansweredFolder(path: path)
        }
    }

    private typealias Opened = (answer: FolderAccess.Answer, folders: [String])

    /// Returns nil if the folder is gone.
    private func open(
        _ path: String, isListed: Bool, shouldStop: () -> String?
    ) throws -> Opened? {
        let result = Mutex<Result<Opened?, any Error>?>(nil)
        let done = DispatchSemaphore(value: 0)
        // On a thread of its own, because one that waits for an answer from the user cannot be ended.
        Thread.detachNewThread { [system] in
            let opened = Result {
                try DownloadPolicy.withoutDownloads {
                    Self.open(path, isListed: isListed, system: system)
                }
            }
            result.withLock { $0 = opened }
            done.signal()
        }
        let start = SuspendingClock.now
        while done.wait(timeout: .now() + min(1, limit)) == .timedOut {
            if let reason = shouldStop() {
                throw RepositoryError.restic(.stopped, reason: reason)
            }
            if start.duration(to: .now) >= .seconds(limit) { return (.unanswered, []) }
        }
        return try result.withLock { $0 }?.get()
    }

    /// - Parameter isListed: whether to read all names. Otherwise the first is enough, because that can take long.
    private static func open(_ path: String, isListed: Bool, system: FileSystem) -> Opened? {
        let descriptor = system.openFolder(path)
        guard descriptor >= 0 else { return answer(to: errno).map { ($0, []) } }
        guard let stream = fdopendir(descriptor) else {
            close(descriptor)
            return (.refused, [])
        }
        defer { closedir(stream) }
        var folders: [String] = []
        while true {
            errno = 0
            guard let entry = system.nextEntry(stream) else {
                return errno == 0 ? (.allowed, folders) : answer(to: errno).map { ($0, folders) }
            }
            guard isListed else { return (.allowed, []) }
            // Links are not followed, as in a backup.
            guard Int32(entry.pointee.d_type) == Int32(DT_DIR) else { continue }
            let name = withUnsafePointer(to: &entry.pointee.d_name) {
                String(cString: UnsafeRawPointer($0).assumingMemoryBound(to: CChar.self))
            }
            if name != ".", name != ".." { folders.append(name) }
        }
    }

    private static func answer(to error: Int32) -> FolderAccess.Answer? {
        switch error {
        case ENOENT: nil
        // Its list is only in iCloud, and we do not download it here. macOS has let us in.
        case EDEADLK: .allowed
        default: .refused
        }
    }
}

/// macOS neither opened nor refused this folder.
struct UnansweredFolder: Error, Equatable, CustomStringConvertible {
    var path: String

    /// For the user.
    var description: String {
        "No answer when opening “\(path)”. macOS may be asking whether Backfetch may have access. "
            + "Answer that question, or decide in System Settings under Privacy & Security.\n\nIf the folder "
            + "is on another disk or a server, check the connection."
    }
}
