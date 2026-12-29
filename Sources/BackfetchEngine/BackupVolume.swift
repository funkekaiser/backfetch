import BackfetchCore
import Foundation
import Synchronization

/// Shows all backups of one place as a read-only volume, so that they can be browsed in Finder.
///
/// restic reads and decrypts everything, without a lock, so that this is never in the way of a backup or a clean-up.
/// If this program ends without ``stop()``, macOS removes the volume within a minute.
public final class BackupVolume: MountedBackups {
    /// Whether the volume is there.
    public enum State: Equatable, Sendable {
        /// There is none: not started, stopped, or ejected in Finder.
        case stopped
        /// The list of backups is being read.
        case starting
        /// It is there. If some backups are damaged, only the others are shown.
        case mounted(URL, areSomeUnreadable: Bool)
    }

    /// What Finder calls the volume, such as "Backups on T7".
    public let name: String
    private let repository: Repository
    /// Where the folders of all volumes are.
    private let parent: URL
    /// See ``NFSMount``. Tests must not open anything in Finder.
    private let isHidden: Bool
    private let listLimit: Duration
    /// In seconds. See ``VolumeContents``.
    private let patience: TimeInterval
    private let freeSpace: (@Sendable () -> Int64)?
    private let lastAttempt: @Sendable () -> Status.Attempt?
    private let current = Mutex<(state: State, server: VolumeServer?)>((.stopped, nil))

    /// Creates a value. Nothing is started yet.
    ///
    /// - Parameters:
    ///   - repository: opened with ``Connection/repository(for:)``, so that it is known to be the right one.
    ///   - place: what the user calls the place of the backups.
    ///   - parent: where the folders of all volumes are.
    ///   - lastAttempt: from the ``Status`` of these backups. Asked for each time when the list of backups is read.
    init(
        repository: Repository, place: String, parent: URL = BackupVolume.usualParent,
        isHidden: Bool = false, listLimit: Duration = .seconds(5 * 60),
        patience: TimeInterval = 120, freeSpace: (@Sendable () -> Int64)? = nil,
        lastAttempt: @escaping @Sendable () -> Status.Attempt? = { nil }
    ) {
        var repository = repository
        // It leaves nothing behind that it would have to tidy up.
        repository.restic.timeToStop = { 2 }
        self.repository = repository
        self.parent = parent
        self.isHidden = isHidden
        self.listLimit = listLimit
        self.patience = patience
        self.freeSpace = freeSpace
        self.lastAttempt = lastAttempt
        name = VolumeLayout.volumeName(for: place)
    }

    /// In the temporary folder of the user, which is outside of the home folder.
    static let usualParent = FileManager.default.temporaryDirectory
        .appending(path: "app.backfetch.volumes")

    /// Whether the volume is there. It can be ejected in Finder at any time.
    public var state: State { current.withLock { $0.state } }

    /// See ``MountedBackups/folder``.
    public var folder: URL? {
        guard case .mounted(let folder, _) = state else { return nil }
        return folder
    }

    /// See ``MountedBackups/areSomeUnreadable``.
    public var areSomeUnreadable: Bool {
        guard case .mounted(_, let areSomeUnreadable) = state else { return false }
        return areSomeUnreadable
    }

    /// Where macOS reaches our server.
    var port: UInt16? { current.withLock { $0.server?.port } }

    /// Removes what a crash has left. For the start of the app. ``start()`` does it too.
    static func removeLeftovers(in parent: URL = usualParent) throws {
        try VolumeFolder.removeLeftovers(in: parent)
    }

    /// Reads the list of backups and mounts the volume. Returns where it is mounted. To stop it before that, cancel
    /// the task. Throws if there is nothing to show.
    @discardableResult
    public func start() async throws -> URL {
        try current.withLock {
            guard $0.state == .stopped else { throw VolumeError.alreadyThere }
            $0.state = .starting
        }
        return try await onOwnThread { try self.mount(shouldStop: $0) }
    }

    /// See ``MountedBackups/eject()``.
    public func eject() async throws {
        // Finder can still be loading a preview.
        let limit = ContinuousClock.now + .seconds(5)
        while let folder {
            do {
                // The same way as in Finder, which can close its windows first. The alert would be one of macOS.
                try await FileManager.default.unmountVolume(at: folder, options: .withoutUI)
                break
            } catch {
                if self.folder == nil { break }
                if ContinuousClock.now > limit {
                    let user = (error as NSError)
                        .userInfo[NSFileManagerUnmountDissentingProcessIdentifierErrorKey]
                    throw BackupsInUse(volume: name, program: Self.appName(of: user as? pid_t))
                }
                try await Task.sleep(for: .milliseconds(300))
            }
        }
        // Our side follows at once.
        try await stop()
    }

    /// The name of an app as the user knows it. Nil for other programs, whose names say nothing.
    private static func appName(of process: pid_t?) -> String? {
        guard let process else { return nil }
        var path = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let count = proc_pidpath(process, &path, UInt32(path.count))
        return count > 0
            ? appName(inPath: String(decoding: path[..<Int(count)], as: UTF8.self)) : nil
    }

    static func appName(inPath path: String) -> String? {
        path.split(separator: "/").first { $0.hasSuffix(".app") }.map { String($0.dropLast(4)) }
    }

    /// Removes the volume, also while a program reads from it. Returns when it is gone. Throws if macOS keeps it,
    /// which it then shows without its contents.
    public func stop() async throws {
        try await onOwnThread { _ in
            guard let server = self.current.withLock({ $0.server }) else { return }
            server.stop()
            if case .mounted(let mountPoint, _) = self.state { try? NFSMount.unmount(mountPoint) }
            let limit = ContinuousClock.now + .seconds(20)
            while self.state != .stopped {
                // By now, macOS should have ended the connection itself.
                if ContinuousClock.now > limit - .seconds(15) { server.disconnect() }
                if ContinuousClock.now > limit { throw VolumeError.stillThere }
                Thread.sleep(forTimeInterval: 0.02)
            }
        }
    }

    private func mount(shouldStop: @escaping @Sendable () -> String?) throws -> URL {
        var ours: VolumeFolder?
        do {
            var reading = repository
            reading.shouldStop = shouldStop
            let (snapshots, areSomeUnreadable) = try reading.readableSnapshots()
            let moments = VolumeLayout.moments(
                for: snapshots, lastAttempt: lastAttempt(), timeZone: .current)
            if moments.isEmpty {
                if areSomeUnreadable { throw UnreadableBackups(others: []) }
                throw VolumeError.noBackups
            }

            if let reason = shouldStop() {
                throw RepositoryError.restic(.stopped, reason: reason)
            }

            let folder = try VolumeFolder(name: name, in: parent)
            ours = folder
            let jobs = VolumeJobs(lock: NSCondition())
            var repository = repository
            repository.shouldStop = {
                jobs.lock.withLock { jobs.isStopping } ? "the volume is removed" : nil
            }
            let contents = folder.contents.path
            let server = try VolumeServer(
                jobs: jobs,
                tree: VolumeTree(
                    moments: moments,
                    repository: repository, jobs: jobs, listLimit: listLimit,
                    // Nobody should wait for a folder as long as for a file.
                    folderLimit: patience / 2, lastAttempt: lastAttempt),
                contents: VolumeContents(
                    folder: folder.contents, repository: repository, jobs: jobs,
                    patience: patience, freeSpace: freeSpace ?? { Self.usableSpace(at: contents) }))
            current.withLock { $0.server = server }
            // From here on, the end of the connection tidies up, whatever ends it.
            ours = nil
            server.start {
                _ = server.isResticGone()
                folder.remove()
                self.current.withLock { $0 = (.stopped, nil) }
            }
            do {
                try NFSMount.mount(
                    name: name, port: server.port, root: server.rootHandle, at: folder.mountPoint,
                    isHidden: isHidden)
            } catch {
                server.disconnect()
                throw VolumeError.notMounted("\(error)")
            }
            current.withLock {
                // Unless it was ejected already.
                if $0.server === server {
                    $0.state = .mounted(folder.mountPoint, areSomeUnreadable: areSomeUnreadable)
                }
            }
            return folder.mountPoint
        } catch {
            ours?.remove()
            // Otherwise the end of the server does it.
            current.withLock { if $0.server == nil { $0.state = .stopped } }
            throw error
        }
    }

    /// The space that a Mac needs to work. More than for a backup, so that the volume gives way first.
    static let reserve = 2 * BackupWatch.floor

    private static func usableSpace(at path: String) -> Int64 {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return 0 }
        return Int64(info.f_bavail) * Int64(info.f_bsize) - reserve
    }
}

/// Why the volume with the backups is not there, or still there.
public enum VolumeError: Error, Equatable, CustomStringConvertible {
    /// There is nothing to show.
    case noBackups
    /// It is there or just being started.
    case alreadyThere
    /// macOS did not mount it.
    case notMounted(String)
    /// macOS did not remove it.
    case stillThere

    /// For the user.
    public var description: String {
        switch self {
        case .noBackups:
            "There are no backups in this location yet. Try again once the first one is finished."
        case .alreadyThere:
            "Your backups are already shown in Finder."
        case .notMounted(let reason):
            "macOS could not show your backups in Finder: \(reason)"
        case .stillThere:
            "macOS could not remove the volume with your backups. Restart the Mac to get rid of it."
        }
    }
}
