import BackfetchCore
import Darwin
import Foundation
import Synchronization

/// Starts restic for one repository.
public struct ResticRunner: Sendable {
    /// The restic program.
    public var executable: URL
    /// Where the backup lives, as restic writes it.
    public var repository: String
    /// The repository password. restic reads it from stdin, because other programs of the same
    /// user can see arguments and environment variables.
    public var password: String
    /// restic's cache.
    public var cacheDirectory: URL
    /// Storage credentials and the like. Nothing else is taken over from our own environment
    /// except the few variables in `inheritedVariables`.
    public var environment: [String: String] = [:]
    /// Options that go before every command, such as `-o s3.region=…`.
    public var options: [String] = []
    /// Where restic runs, or nil for our own folder. For SFTP, ssh finds its settings there.
    public var workingDirectory: URL?
    /// The connection, if the repository is in a shared folder. While its server is silent, restic does not even end when
    /// it is killed.
    package var share: ShareMount?
    /// How many seconds restic may take to stop by itself before it is killed. Asked when it is told to stop.
    var timeToStop: @Sendable () -> TimeInterval = { Self.usualTimeToStop }
    /// With a slow connection, restic was seen to need 12 to 30 seconds. If it is killed, unfinished files stay in the
    /// repository that nothing ever removes.
    static let usualTimeToStop: TimeInterval = 45
    /// What restic has to fulfil before it runs, see ``ResticSignature/ofThisApp()``. Only tests have their own.
    var signature: @Sendable () throws -> ResticSignature? = { try ResticSignature.ofThisApp() }
    /// Also gets each line, before whoever runs the command, for showing how far it has got.
    var onOutput: @Sendable (String) -> Void = { _ in }

    private static let inheritedVariables = ["HOME", "USER", "LOGNAME", "TMPDIR"]
    /// Not taken over from our environment. Otherwise a program named "ssh" in some other folder
    /// could run in place of the one that belongs to macOS.
    private static let searchPath = "/usr/bin:/bin:/usr/sbin:/sbin"
    /// How long the streams must be silent after the end of restic until we stop reading.
    private static let silence: Duration = .seconds(5)

    /// Creates a runner. Nothing is started yet.
    public init(executable: URL, repository: String, password: String, cacheDirectory: URL) {
        self.executable = executable
        self.repository = repository
        self.password = password
        self.cacheDirectory = cacheDirectory
    }

    /// How restic ended.
    public struct Exit: Equatable, Sendable {
        /// restic's exit code, or 128 plus the signal that ended it.
        public var code: Int32
        /// Why we stopped it, or nil if it ended by itself.
        public var stopReason: String?
        /// False if it was killed, but macOS still holds it up on a shared folder. It does nothing any more.
        var hasEnded = true
    }

    /// Runs one command and waits until it ends. Blocks the calling thread.
    ///
    /// - Parameters:
    ///   - arguments: the command and its arguments, without repository and password.
    ///   - onLine: gets each line from stdout and stderr. Never called twice at the same time.
    ///   - shouldStop: asked about once a second. A returned reason stops restic.
    public func run(
        _ arguments: [String],
        onLine: @escaping @Sendable (String) -> Void,
        shouldStop: () -> String? = { nil }
    ) throws -> Exit {
        // It could not even remove its lock again.
        if timeToStop() <= 0, let reason = shouldStop() {
            return Exit(code: 128 + SIGINT, stopReason: reason)
        }
        let process = try start(["--repo", repository] + options + arguments)

        // Both streams must be read at the same time, or restic blocks when one of them is full.
        let gate = Mutex(true)
        let activity = Mutex((busyReaders: 0, last: ContinuousClock.now))
        let setBusy: @Sendable (Bool) -> Void = { isBusy in
            activity.withLock { $0 = ($0.busyReaders + (isBusy ? 1 : -1), .now) }
        }
        let deliver: @Sendable (String) -> Void = { [share] line in
            if let share, ResticFailure.isTroubleAtDestination(line) { share.recordInterruption() }
            gate.withLock { isOpen in
                guard isOpen else { return }
                onOutput(line)
                onLine(line)
            }
        }
        let readers = DispatchGroup()
        Self.read(process.output, in: readers, setBusy: setBusy, onLine: deliver)
        Self.read(process.errors, in: readers, setBusy: setBusy, onLine: deliver)
        Self.send(password + "\n", to: process.input)

        var stopReason: String?
        var killTime: ContinuousClock.Instant?
        var endOfPatience: ContinuousClock.Instant?
        while !process.waitForExit(seconds: 1) {
            if let killTime {
                guard ContinuousClock.now >= killTime else { continue }
                if let endOfPatience, ContinuousClock.now >= endOfPatience {
                    // Later lines must not reach anybody who has already moved on.
                    gate.withLock { $0 = false }
                    return Exit(code: 128 + SIGKILL, stopReason: stopReason, hasEnded: false)
                }
                // restic can ignore SIGINT while a read is blocked.
                process.send(SIGKILL)
                if let share, endOfPatience == nil, !process.waitForExit(seconds: 1) {
                    share.force()
                    endOfPatience = .now + .seconds(share.limits.killing)
                }
            } else if let reason = shouldStop() ?? share?.reasonToStop() {
                stopReason = reason
                process.send(SIGINT)
                let limit = share.map { min($0.limits.stopping, timeToStop()) } ?? timeToStop()
                killTime = .now + .seconds(limit)
            }
        }
        let exitTime = ContinuousClock.now
        // Read everything that restic wrote, however long that takes. Only then stop, because a
        // child of restic, such as ssh, can keep the streams open.
        while readers.wait(timeout: .now() + 0.2) == .timedOut {
            let (busyReaders, last) = activity.withLock { $0 }
            if busyReaders == 0, max(last, exitTime).duration(to: .now) >= Self.silence,
                !Self.hasMore(process.output), !Self.hasMore(process.errors)
            {
                break
            }
        }
        return Exit(code: process.exitCode, stopReason: stopReason)
    }

    private func start(_ arguments: [String]) throws -> ChildProcess {
        let environment = childEnvironment()
        let ours = try signature()
        if let share {
            return try share.start(
                executable: executable.path, arguments: arguments, environment: environment,
                workingDirectory: workingDirectory?.path, signature: ours)
        }
        return try ChildProcess(
            executable: executable.path, arguments: arguments, environment: environment,
            workingDirectory: workingDirectory?.path, signature: ours)
    }

    private func childEnvironment() -> [String: String] {
        let own = ProcessInfo.processInfo.environment
        var result = own.filter { Self.inheritedVariables.contains($0.key) }
        result["PATH"] = Self.searchPath
        result["RESTIC_CACHE_DIR"] = cacheDirectory.path
        return result.merging(environment) { _, new in new }
    }

    private static func send(_ text: String, to handle: FileHandle) {
        // Without this, a restic that has already ended would take us down with SIGPIPE.
        _ = fcntl(handle.fileDescriptor, F_SETNOSIGPIPE, 1)
        // If restic is gone, its exit code tells the story, so an error here is not interesting.
        try? handle.write(contentsOf: Data(text.utf8))
        try? handle.close()
    }

    /// Whether something waits to be read. On a very busy Mac, a reader can be late by seconds.
    private static func hasMore(_ handle: FileHandle) -> Bool {
        var stream = pollfd(fd: handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
        return poll(&stream, 1, 0) > 0
    }

    private static func read(
        _ handle: FileHandle, in group: DispatchGroup,
        setBusy: @escaping @Sendable (Bool) -> Void,
        onLine: @escaping @Sendable (String) -> Void
    ) {
        group.enter()
        Thread.detachNewThread {
            defer { group.leave() }
            var pending = Data()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                // Not `FileHandle.read(upToCount:)`, which waits until it has that much. Local
                // copies would be removed, and a full disk noticed, seconds too late.
                let count = Darwin.read(handle.fileDescriptor, &buffer, buffer.count)
                if count < 0, errno == EINTR { continue }
                if count <= 0 { break }
                setBusy(true)
                // Only what is new can have a line break: a line can be many megabytes long.
                var rest = buffer[..<count]
                while let end = rest.firstIndex(of: UInt8(ascii: "\n")) {
                    pending.append(contentsOf: rest[..<end])
                    onLine(String(decoding: pending, as: UTF8.self))
                    pending.removeAll()
                    rest = rest[(end + 1)...]
                }
                pending.append(contentsOf: rest)
                setBusy(false)
            }
            guard !pending.isEmpty else { return }
            setBusy(true)
            onLine(String(decoding: pending, as: UTF8.self))
            setBusy(false)
        }
    }
}
