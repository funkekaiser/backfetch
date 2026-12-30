import BackfetchCore
import Darwin
import Foundation
import NetFS
import Synchronization

/// A connection to a shared folder (SMB) of our own, which Finder does not show. Never one of the user.
///
/// While the server is silent, whoever touches a file there is held up inside macOS, and not even SIGKILL ends that. So
/// this process never opens anything on the share. Only children do, and nobody waits for one without a limit.
///
/// **The folder where the share is mounted is only removed when every child has ended and macOS has said that nothing is
/// mounted there.** A restic that is still alive would make it again, write the backup to this Mac and call that a success.
/// As long as the folder is there, that cannot happen, because nobody may write in it. And macOS can still be working on a
/// connection that we have given up, or on an end by force: without its folder, the share could not be disconnected any
/// more. So the folder can stay behind, empty, until the Mac is restarted.
///
/// macOS answers from its memory what was written over the same connection, even if the server has lost it. So what
/// counts has to be seen over a new one, see ``renewed(password:shouldStop:)``.
package final class ShareMount: Sendable {
    package let share: Destination.Share
    let mountPoint: URL
    package let limits: ShareLimits
    private let parent: URL
    private let folder: URL
    /// Held as long as this process uses the share. The system releases it when the process ends, however it ends.
    private let lock: Int32
    private let watch: ShareWatch

    /// What macOS has said.
    private enum Connection {
        /// There is none.
        case none
        /// Nothing yet, or nothing any more: there can be one now, or later.
        case unknown
        case connected
    }

    private struct State {
        /// Those that may still be running.
        var children: [ChildProcess] = []
        var connection = Connection.none
        var isLoginConfirmed = false
        var isClosed = false
        var isForced = false
    }
    private let state = Mutex(State())

    /// Where macOS reports the end of a request. It uses the queue even after we have let go of it, so there is one for
    /// good. A queue of our own starts also while the threads that queues share are all held up.
    private static let answers = DispatchQueue(label: "app.backfetch.shares")

    // MARK: - Connecting

    /// Where the shares of this user are mounted. Not in the home folder, or a backup would contain itself. Not in the
    /// folder for temporary files either, where macOS deletes what is old.
    package static func usualParent() throws -> URL {
        var path = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_DIR, &path, path.count) > 0 else {
            throw POSIXFailure("confstr")
        }
        return path.withUnsafeBufferPointer {
            URL(
                filePath: String(
                    decoding: $0.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self))
        }.appending(path: "app.backfetch.shares")
    }

    /// Connects a shared folder. Throws a ``ShareProblem`` if that is not possible.
    ///
    /// It says nothing about whether macOS lets us use the files, see ``look()``, or whether user and password are right,
    /// see ``isLoginConfirmed``.
    ///
    /// - Parameters:
    ///   - parent: the folder for all connections.
    ///   - shouldStop: asked twice a second.
    package static func connect(
        to share: Destination.Share, password: String, in parent: URL,
        limits: ShareLimits = ShareLimits(), shouldStop: () -> String? = { nil }
    ) throws -> ShareMount {
        try removeLeftovers(in: parent, limits: limits)
        let mount = try ShareMount(share: share, in: parent, limits: limits)
        do {
            try mount.connect(password: password, shouldStop: shouldStop)
            try mount.checkConnection()
        } catch {
            // Also after a time limit, when it could just have been connected.
            mount.disconnect(isStopping: true)
            throw error
        }
        return mount
    }

    /// Makes the folder and connects nothing.
    init(share: Destination.Share, in parent: URL, limits: ShareLimits) throws {
        self.share = share
        self.limits = limits
        self.parent = parent
        watch = ShareWatch(limits: limits)
        let session = try Self.prepared(parent).appending(path: Self.bootSession())
        folder = session.appending(path: UUID().uuidString)
        mountPoint = folder.appending(path: "mount")
        guard mkdir(session.path, 0o700) == 0 || errno == EEXIST, mkdir(folder.path, 0o700) == 0
        else { throw POSIXFailure("mkdir") }
        lock = open(folder.path, O_RDONLY | O_CLOEXEC)
        guard lock >= 0 else { throw POSIXFailure("open") }
        // Waits only for somebody who has just looked for leftovers. Nothing is mounted here yet, so that takes no time.
        guard flock(lock, LOCK_EX) == 0, mkdir(mountPoint.path, 0o500) == 0,
            // So that nobody else removes the folder in it by mistake.
            chmod(folder.path, 0o500) == 0
        else {
            let failure = POSIXFailure("flock, mkdir or chmod")
            close(lock)
            throw failure
        }
    }

    deinit {
        // If nobody has disconnected it, the next connection does, as after a crash.
        close(lock)
    }

    private func connect(password: String, shouldStop: () -> String?) throws {
        guard let address = URL(string: share.address) else { throw ShareProblem.notFound }
        let opening: NSMutableDictionary = [
            kNAUIOptionKey: kNAUIOptionNoUI, kNetFSUseGuestKey: false,
            // Otherwise it fails if the user has the same share open in Finder.
            kNetFSForceNewSessionKey: true,
        ]
        let mounting: NSMutableDictionary = [
            kNetFSMountAtMountDirKey: true, kNetFSSoftMountKey: true,
            kNetFSMountFlagsKey: Int(MNT_DONTBROWSE | MNT_NOSUID | MNT_NODEV),
        ]
        let storedLogins = StoredLogins.names()
        let answer = ShareAnswer()
        let start = SuspendingClock.now
        state.withLock { $0.connection = .unknown }
        var request: AsyncRequestID?
        let code = NetFSMountURLAsync(
            address as CFURL, mountPoint as CFURL, share.user as CFString, password as CFString,
            opening, mounting, &request, Self.answers
        ) { code, _, _ in answer.give(code) }
        guard code == 0 else { throw refusal(code, since: start) }
        while true {
            if let code = answer.wait(seconds: 0.5) {
                guard code == 0 else { throw refusal(code, since: start) }
                // If ours was good, macOS has stored it now. If it took another one, that was there before.
                let isNew = storedLogins.map { StoredLogins.names()?.isSubset(of: $0) == false }
                state.withLock { state in
                    state.connection = .connected
                    state.isLoginConfirmed = isNew ?? false
                }
                return
            }
            let reason = shouldStop()
            guard reason != nil || start.duration(to: .now) >= .seconds(limits.connecting) else {
                continue
            }
            if let request { NetFSMountURLCancel(request) }
            if let reason { throw RepositoryError.restic(.stopped, reason: reason) }
            throw ShareProblem.silent
        }
    }

    /// Remembers that there is no connection.
    private func refusal(_ code: Int32, since start: SuspendingClock.Instant) -> ShareProblem {
        state.withLock { $0.connection = .none }
        return ShareProblem(
            code: code, share: share.share, after: start.duration(to: .now) / .seconds(1))
    }

    private func checkConnection() throws {
        let found = try Volumes.mounted().filter { $0.mountPoint == mountPoint.path }
        guard found.count == 1, let volume = found.first, volume.type == "smbfs",
            share.isConnected(as: volume.device)
        else { throw ShareProblem.otherShare }
    }

    /// Whether the server has certainly accepted this user with this password.
    ///
    /// If it refuses them, macOS tries all logins that it has stored, also those of other users, and does not say so. That
    /// cannot be turned off. If this one was stored before, for example because the share is open in Finder, nobody knows
    /// which password was used.
    package var isLoginConfirmed: Bool { state.withLock { $0.isLoginConfirmed } }

    /// Disconnects, and connects anew. Only what is seen over the new connection counts, good news and bad news alike.
    ///
    /// The new one also knows whether the old one was interrupted, up to its end. If there is no new one, ask the old one.
    package func renewed(
        password: String, shouldStop: () -> String? = { nil }
    ) throws -> ShareMount {
        disconnect()
        let next = try Self.connect(
            to: share, password: password, in: parent, limits: limits, shouldStop: shouldStop)
        if wasInterrupted { next.recordInterruption() }
        return next
    }

    // MARK: - Using it

    /// The backup folder, for children.
    package var backupFolder: String { path(of: share.folder) }

    /// The full path of something in the shared folder, for children.
    package func path(of item: String) -> String { mountPoint.appending(path: item).path }

    /// The repository as restic writes it.
    package var repository: String { Destination.Folder.repository(at: backupFolder) }

    /// Opens the backup folder for the first time. Only now macOS asks the user whether we may use files on servers, and
    /// holds up whoever opened the folder until there is an answer.
    package func look(shouldStop: () -> String? = { nil }) throws {
        try useFolder("/bin/ls", ["--", backupFolder], shouldStop: shouldStop)
    }

    /// Makes the backup folder, if it is not there yet. The same as ``look()`` otherwise. Only for setup.
    package func makeFolder(shouldStop: () -> String? = { nil }) throws {
        try useFolder("/bin/mkdir", ["-p", "--", backupFolder], shouldStop: shouldStop)
        try look(shouldStop: shouldStop)
    }

    private func useFolder(
        _ program: String, _ arguments: [String], shouldStop: () -> String?
    ) throws {
        let result = try run(
            program, arguments, limit: limits.firstLook, shouldStop: shouldStop)
        guard let result else { throw ShareProblem.noFirstAnswer }
        guard result.code == 0 else { throw ShareProblem(toolErrors: result.errors) }
    }

    /// Whether this user cannot write to a file or folder on the share.
    func isReadOnly(_ path: String) -> Bool {
        let result = try? run(
            "/bin/test", ["-e", path, "-a", "!", "-w", path], limit: limits.firstLook)
        return result?.code == 0
    }

    /// The space on the server, or nil if it does not say.
    package func space() -> FullDisk.Space? {
        guard let result = try? run("/bin/df", ["-kP", mountPoint.path], limit: limits.noSign),
            result.code == 0
        else { return nil }
        return FullDisk.Space(df: result.output, mountPoint: mountPoint.path)
    }

    /// Whether the server itself answers. About a hanging server, macOS soon repeats what it remembers, such as the free
    /// space. It cannot know a name that nobody has used yet.
    private func isAnswering() -> Bool {
        let name = path(of: UUID().uuidString)
        guard let result = try? run("/bin/ls", ["-d", "--", name], limit: limits.noSign) else {
            return false
        }
        // Without the share, the name would not be there either, but on this Mac.
        return result.errors.contains("No such file or directory") && space() != nil
    }

    /// Why restic has to be stopped, or nil. Ask it about once a second while restic works.
    func reasonToStop() -> String? {
        // Not held by this object, or a question without an answer would keep it.
        watch.isSilent(asking: { [weak self] in self?.isAnswering() ?? false })
            ? ShareProblem.stoppedAnswering.description : nil
    }

    /// Whether this connection or one before it was interrupted at any time. The server may then have lost data that it had
    /// already confirmed, and only a check finds that. Not complete before the connection has ended, so ask the new one
    /// from ``renewed(password:shouldStop:)``, or ask after ``disconnect(isStopping:)``.
    package var wasInterrupted: Bool { watch.wasInterrupted }

    func recordInterruption() { watch.recordInterruption() }

    /// Runs one of the small programs of macOS. Nil if it did not end in time. It is killed then, but nobody waits for
    /// its end.
    package func run(
        _ program: String, _ arguments: [String], limit: TimeInterval,
        shouldStop: () -> String? = { nil }
    ) throws -> Tool.Result? {
        let child = try start(
            executable: program, arguments: arguments, environment: [:], workingDirectory: nil)
        try? child.input.close()
        let output = StreamReader(child.output)
        let errors = StreamReader(child.errors)
        let start = SuspendingClock.now
        while !child.waitForExit(seconds: min(0.5, limit)) {
            let reason = shouldStop()
            guard reason != nil || start.duration(to: .now) >= .seconds(limit) else { continue }
            child.send(SIGKILL)
            if let reason { throw RepositoryError.restic(.stopped, reason: reason) }
            return nil
        }
        return Tool.Result(code: child.exitCode, output: output.text(), errors: errors.text())
    }

    /// Starts a child that may use the share. All have to be started here, so that ``disconnect(isStopping:)`` knows them.
    func start(
        executable: String, arguments: [String], environment: [String: String],
        workingDirectory: String?, signature: ResticSignature? = nil
    ) throws -> ChildProcess {
        try state.withLock { state in
            guard !state.isClosed else { throw ShareProblem.interrupted }
            let child = try ChildProcess(
                executable: executable, arguments: arguments, environment: environment,
                workingDirectory: workingDirectory, signature: signature)
            state.children.removeAll { $0.waitForExit(seconds: 0) }
            state.children.append(child)
            return child
        }
    }

    // MARK: - Disconnecting

    /// Disconnects the share by force, so that macOS lets go of whoever is held up there. Does not wait: that can take
    /// minutes, and goes on even if our program is killed.
    func force() {
        recordInterruption()
        state.withLock { $0.isForced = true }
        _ = try? Self.unmount(mountPoint, byForce: true)
    }

    /// Disconnects the share, which has to happen exactly once. If it does not work normally, then by force and without
    /// waiting for it.
    ///
    /// - Parameter isStopping: whether there is little time.
    /// - Returns: whether nothing is left of it on this Mac.
    @discardableResult
    package func disconnect(isStopping: Bool = false) -> Bool {
        let before = state.withLock { state in
            defer { state.isClosed = true }
            return state
        }
        guard !before.isClosed else { return false }
        defer { flock(lock, LOCK_UN) }

        let limit =
            before.isForced ? 0 : isStopping ? limits.disconnectingAfterStop : limits.disconnecting
        let end = SuspendingClock.now + .seconds(limit)
        var haveAllEnded = true
        for child in before.children where !child.waitForExit(seconds: Self.seconds(until: end)) {
            haveAllEnded = false
        }
        let isGone =
            switch before.connection {
            case .none: true
            case .unknown: false
            // While somebody uses it, macOS would refuse.
            case .connected: haveAllEnded && !before.isForced && unmountNormally(until: end)
            }
        if !isGone, !before.isForced { force() }
        // The rule that protects from a backup on this Mac, see above. It is not enough that macOS does not list the share:
        // while an end by force is under way, it does not do so either, and even `rmdir` would be held up.
        return haveAllEnded && isGone && Self.removeFolder(folder)
    }

    /// Whether macOS has said in time that the share is disconnected.
    private func unmountNormally(until end: SuspendingClock.Instant) -> Bool {
        if hasReconnected(until: end) { recordInterruption() }
        guard let child = try? Self.unmount(mountPoint, byForce: false) else { return false }
        guard child.waitForExit(seconds: Self.seconds(until: end)) else {
            child.send(SIGKILL)
            return false
        }
        return child.exitCode == 0 && !isMounted
    }

    /// Whether macOS had to connect again, or does not say. It does that by itself if a server crashes and is back soon, and
    /// restic then notices nothing.
    private func hasReconnected(until end: SuspendingClock.Instant) -> Bool {
        guard
            let child = try? ChildProcess(
                executable: "/usr/bin/smbutil", arguments: ["statshares", "-m", mountPoint.path],
                environment: [:], workingDirectory: nil)
        else { return true }
        try? child.input.close()
        let output = StreamReader(child.output)
        guard child.waitForExit(seconds: Self.seconds(until: end)) else {
            child.send(SIGKILL)
            return true
        }
        return output.text().firstMatch(of: /SESSION_RECONNECT_COUNT +0\s/) == nil
    }

    private static func seconds(until end: SuspendingClock.Instant) -> TimeInterval {
        max(0, SuspendingClock.now.duration(to: end) / .seconds(1))
    }

    /// Never with contents. There should be none.
    private static func removeFolder(_ folder: URL) -> Bool {
        chmod(folder.path, 0o700) == 0 && rmdir(folder.appending(path: "mount").path) == 0
            && rmdir(folder.path) == 0
    }

    /// Also true if macOS does not say.
    private var isMounted: Bool {
        (try? Volumes.mounted().contains { $0.mountPoint == mountPoint.path }) ?? true
    }

    private static func unmount(_ folder: URL, byForce: Bool) throws -> ChildProcess {
        let child = try ChildProcess(
            executable: "/sbin/umount", arguments: (byForce ? ["-f"] : []) + [folder.path],
            environment: [:], workingDirectory: nil)
        try? child.input.close()
        return child
    }

    /// Disconnects by force what crashed programs have left.
    ///
    /// Their restic may still be alive, so the folders stay until the Mac is restarted. Those from before that are
    /// removed.
    package static func removeLeftovers(
        in parent: URL, limits: ShareLimits = ShareLimits()
    ) throws {
        let parent = try prepared(parent)
        let current = try bootSession()
        let mounted = Set(try Volumes.mounted().map(\.mountPoint))
        var unmounts: [(child: ChildProcess, lock: Int32)] = []
        for session in names(in: parent) {
            let isOver = session.lastPathComponent != current
            for folder in names(in: session) {
                let mountPoint = folder.appending(path: "mount")
                let isMounted = mounted.contains(mountPoint.path)
                if isOver, !isMounted {
                    _ = removeFolder(folder)
                } else if isMounted, let lock = lockIfFree(folder) {
                    if let child = try? unmount(mountPoint, byForce: true) {
                        unmounts.append((child, lock))
                    } else {
                        close(lock)
                    }
                }
            }
            if isOver { rmdir(session.path) }
        }
        let end = SuspendingClock.now + .seconds(limits.leftovers)
        for unmount in unmounts {
            _ = unmount.child.waitForExit(seconds: seconds(until: end))
            flock(unmount.lock, LOCK_UN)
            close(unmount.lock)
        }
    }

    /// The folders of all shares that are connected there. Never waits for a server.
    package static func connected(in parent: URL) throws -> [String] {
        let parent = try prepared(parent)
        return try Volumes.mounted().map(\.mountPoint).filter { $0.hasPrefix(parent.path + "/") }
    }

    // MARK: - Folders

    /// The folder with its real path, because macOS lists a volume only by that.
    private static func prepared(_ parent: URL) throws -> URL {
        try FileManager.default.createDirectory(
            at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let path = realpath(parent.path, nil) else { throw POSIXFailure("realpath") }
        defer { free(path) }
        return URL(filePath: String(cString: path), directoryHint: .isDirectory)
    }

    /// Changes with every start of the Mac, unlike a clock, which can be wrong.
    static func bootSession() throws -> String {
        var text = [CChar](repeating: 0, count: 64)
        var size = text.count
        guard sysctlbyname("kern.bootsessionuuid", &text, &size, nil, 0) == 0 else {
            throw POSIXFailure("sysctlbyname")
        }
        let name = String(
            decoding: text.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
        guard UUID(uuidString: name) != nil else { throw POSIXFailure("sysctlbyname") }
        return name
    }

    /// Only those that we have made.
    private static func names(in folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { UUID(uuidString: $0) != nil }.map { folder.appending(path: $0) }
    }

    /// Nil if a running program has it.
    private static func lockIfFree(_ folder: URL) -> Int32? {
        let descriptor = open(folder.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return descriptor }
        close(descriptor)
        return nil
    }
}

/// The answer of macOS to a request to connect.
private final class ShareAnswer: Sendable {
    private let code = Mutex<Int32?>(nil)
    private let isThere = DispatchSemaphore(value: 0)

    func give(_ code: Int32) {
        self.code.withLock { $0 = code }
        isThere.signal()
    }

    func wait(seconds: Double) -> Int32? {
        guard isThere.wait(timeout: .now() + seconds) == .success else { return nil }
        return code.withLock { $0 }
    }
}

/// Reads a stream on a thread of its own, so that a program that prints a lot is not held up, and neither are we by one
/// that never ends.
private final class StreamReader: Sendable {
    private let data = Mutex(Data())
    private let isAtEnd = DispatchSemaphore(value: 0)

    init(_ stream: FileHandle) {
        Thread.detachNewThread {
            let all = (try? stream.readToEnd()) ?? Data()
            self.data.withLock { $0 = all }
            self.isAtEnd.signal()
        }
    }

    /// Call it once, after the program has ended.
    func text() -> String {
        isAtEnd.wait()
        return data.withLock { String(decoding: $0, as: UTF8.self) }
    }
}
