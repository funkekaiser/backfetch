import BackfetchCore
import Darwin
import Foundation

/// Answers macOS when somebody looks at the volume: a small NFS server (version 3, RFC 1813) that only reads.
///
/// It listens on this Mac only and serves exactly one connection: the first that knows the secret in ``rootHandle``.
/// Until then, only macOS knows it. After that, other programs can find it out, so it protects nothing any more, and the
/// server must never accept another connection. They only get what the volume lets them have.
final class VolumeServer: @unchecked Sendable {
    /// After 5 seconds without an answer, macOS begins to take the server for gone, and soon removes the volume.
    private static let longestWait: Duration = .seconds(3)
    /// How many may be connected before macOS has shown that it is the right one.
    private static let mostStrangers = 8

    /// The address of the server on this Mac.
    let port: UInt16
    private let listener: Int32
    private let secret = (0..<16).map { _ in UInt8.random(in: .min ... .max) }
    private let user = getuid()
    /// Tells two volumes apart.
    private let volumeID = UInt64.random(in: 1...UInt64(Int64.max))

    /// Protects everything below, the tree and the contents.
    private let lock: NSCondition
    private let jobs: VolumeJobs
    private let tree: VolumeTree
    private let contents: VolumeContents
    private var connection: Int32 = -1
    /// Calls that cannot be answered yet.
    private var waiting: [(call: NFSCall, since: SuspendingClock.Instant)] = []
    /// What was answered with "try later", and when. macOS asks again, unless the program has given up.
    private var postponed: [NFSCall.Question: SuspendingClock.Instant] = [:]
    private var isEnded = false

    init(jobs: VolumeJobs, tree: VolumeTree, contents: VolumeContents) throws {
        lock = jobs.lock
        self.jobs = jobs
        self.tree = tree
        self.contents = contents

        let listener = socket(AF_INET, SOCK_STREAM, 0)
        guard listener >= 0 else { throw POSIXFailure("socket") }
        // Not for programs that a library may start. Ours get no open files in any case, see `ChildProcess`.
        _ = fcntl(listener, F_SETFD, FD_CLOEXEC)
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                // The system chooses the port.
                bind(listener, $0, size) == 0 && listen(listener, Int32(Self.mostStrangers)) == 0
                    && getsockname(listener, $0, &size) == 0
            }
        }
        guard result else {
            let failure = POSIXFailure("listen")
            close(listener)
            throw failure
        }
        self.listener = listener
        port = UInt16(bigEndian: address.sin_port)
    }

    /// How macOS has to call the top folder.
    var rootHandle: [UInt8] { handle(of: tree.root) }

    /// Waits for macOS on a thread of its own, and serves it until the volume is gone. Then calls `onEnd`.
    func start(onEnd: @escaping @Sendable () -> Void) {
        Thread.detachNewThread {
            if var connection = self.accept() {
                Thread.detachNewThread { self.answerWaiting() }
                self.serve(&connection)
                self.lock.withLock {
                    self.isEnded = true
                    self.connection = -1
                    self.lock.broadcast()
                }
                close(connection.descriptor)
            }
            self.stop()
            onEnd()
        }
    }

    /// Ends restic and every wait with an error. The connection stays, because macOS still needs it to unmount.
    func stop() { lock.withLock { jobs.stop() } }

    /// Whether a program waits for something from restic.
    var isAwaited: Bool {
        lock.withLock {
            !waiting.isEmpty
                || postponed.values.contains { $0.duration(to: .now) < VolumeNode.longestPause }
        }
    }

    /// Whether restic has ended. Waits for that, but not longer than a few seconds.
    func isResticGone() -> Bool {
        let limit = Date.now + 5
        return lock.withLock {
            while !jobs.isIdle, lock.wait(until: limit) {}
            return jobs.isIdle
        }
    }

    /// Ends the connection as well.
    func disconnect() {
        lock.withLock {
            jobs.stop()
            if connection >= 0 { shutdown(connection, SHUT_RDWR) }
        }
    }

    /// Waits for whoever knows the secret. Until then we keep listening. Otherwise another program could connect first,
    /// take over the port, and get the secret from macOS.
    private func accept() -> NFSConnection? {
        var strangers: [NFSConnection] = []
        defer {
            close(listener)
            for stranger in strangers { close(stranger.descriptor) }
        }
        while !lock.withLock({ jobs.isStopping }) {
            var events = ([listener] + strangers.map(\.descriptor)).map {
                pollfd(fd: $0, events: Int16(POLLIN), revents: 0)
            }
            guard poll(&events, UInt32(events.count), 100) > 0 else { continue }
            for index in strangers.indices.reversed() where events[index + 1].revents != 0 {
                switch greet(&strangers[index]) {
                case .isMacOS: return strangers.remove(at: index)
                case .isUnknown: break
                case .isStranger: close(strangers.remove(at: index).descriptor)
                }
            }
            guard events[0].revents != 0, let next = NFSConnection(acceptedFrom: listener) else {
                continue
            }
            // Whoever fills all places can only prevent that the volume is mounted.
            if strangers.count == Self.mostStrangers { close(strangers.removeFirst().descriptor) }
            strangers.append(next)
        }
        return nil
    }

    private enum Greeting {
        case isMacOS
        case isUnknown
        case isStranger
    }

    /// Reads what has arrived, without waiting. The only call that is answered without the secret is the empty one,
    /// with which macOS begins.
    private func greet(_ connection: inout NFSConnection) -> Greeting {
        guard connection.receive(canWait: false) else { return .isStranger }
        while let message = try? connection.nextMessage() {
            guard let call = try? NFSCall(message), call.isForNFS else { return .isStranger }
            if call.procedure == NFSCall.Procedure.nothing.rawValue {
                let answer = call.answer.asMessage
                let count = Darwin.send(
                    connection.descriptor, answer, answer.count, MSG_DONTWAIT)
                guard count == answer.count else { return .isStranger }
                continue
            }
            var arguments = call.arguments
            guard let handle = try? arguments.bytes(), hasSecret(handle) else {
                return .isStranger
            }
            lock.withLock { self.connection = connection.descriptor }
            self.handle(message)
            return .isMacOS
        }
        // None of the first calls of macOS is as long.
        return connection.waitingBytes <= 4096 ? .isUnknown : .isStranger
    }

    // MARK: - Messages

    /// Until the connection ends or something wrong arrives.
    private func serve(_ connection: inout NFSConnection) {
        repeat {
            do {
                while let message = try connection.nextMessage() { handle(message) }
            } catch {
                return
            }
        } while connection.receive(canWait: true)
    }

    private func handle(_ message: [UInt8]) {
        guard let call = try? NFSCall(message) else { return }
        lock.withLock {
            if let answer = answer(call) {
                send(answer)
            } else {
                waiting.append((call, .now))
                lock.broadcast()
            }
        }
    }

    /// While holding the lock.
    private func send(_ answer: NFSWriter) {
        var rest = answer.asMessage[...]
        while !rest.isEmpty, connection >= 0 {
            let count = rest.withUnsafeBytes {
                Darwin.send(connection, $0.baseAddress, $0.count, 0)
            }
            if count < 0, errno == EINTR { continue }
            // It is gone, or nobody has read from it for seconds. The thread that reads from it notices the end.
            guard count > 0 else {
                shutdown(connection, SHUT_RDWR)
                return
            }
            rest = rest.dropFirst(count)
        }
    }

    /// Tries all calls that wait again and again, until each has its answer.
    private func answerWaiting() {
        lock.lock()
        defer { lock.unlock() }
        while !isEnded {
            waiting = waiting.filter { call, since in
                var answer = answer(call)
                if answer == nil, since.duration(to: .now) > Self.longestWait {
                    answer = failure(.tryLater, for: call)
                    postponed = postponed.filter {
                        $0.value.duration(to: .now) < VolumeNode.longestPause
                    }
                    postponed[call.question] = .now
                }
                if let answer { send(answer) }
                return answer == nil
            }
            contents.removeUnused()
            // Signalled when restic has finished something. A large file can be read before that.
            let pause: TimeInterval = waiting.isEmpty ? (contents.isEmpty ? 3600 : 10) : 0.1
            _ = lock.wait(until: Date.now + pause)
        }
    }

    // MARK: - Answers

    private func handle(of node: VolumeNode) -> [UInt8] {
        var writer = NFSWriter()
        writer.add(long: node.id)
        return secret + writer.bytes
    }

    private func hasSecret(_ handle: [UInt8]) -> Bool {
        handle.count == secret.count + 8 && handle.starts(with: secret)
    }

    private func node(for handle: [UInt8]) throws -> VolumeNode {
        guard hasSecret(handle) else { throw NFSError.badHandle }
        var reader = NFSReader(Array(handle.dropFirst(secret.count)))
        guard let node = tree.node(try reader.long()) else { throw NFSError.badHandle }
        return node
    }

    private func failure(_ error: NFSError, for call: NFSCall) -> NFSWriter {
        var writer = call.answer
        writer.add(error.rawValue)
        for _ in 0..<call.emptyAttributes { writer.add(0) }
        return writer
    }

    /// Nil if it has to wait for restic.
    private func answer(_ call: NFSCall) -> NFSWriter? {
        guard call.isForNFS else { return call.answer }
        do {
            guard let result = try result(of: call) else {
                return jobs.isStopping ? failure(.unreadable, for: call) : nil
            }
            postponed[call.question] = nil
            var writer = call.answer
            writer.add(result)
            return writer
        } catch {
            postponed[call.question] = nil
            return failure(error as? NFSError ?? .unreadable, for: call)
        }
    }

    private func isReady(_ folder: VolumeNode) throws -> Bool {
        switch tree.load(folder) {
        case .ready: return true
        case .notYet: return false
        case .failed(let error): throw error
        }
    }

    private func result(of call: NFSCall) throws -> NFSWriter? {
        var writer = NFSWriter()
        guard let procedure = NFSCall.Procedure(rawValue: call.procedure) else {
            throw NFSError.readOnly
        }
        if procedure == .nothing { return writer }
        var arguments = call.arguments
        let node = try node(for: try arguments.bytes())
        switch procedure {
        case .attributes, .volumeSpace, .volumeInfo, .limits:
            break
        default:
            // Like the home folder: for its user only, not even for the system.
            guard call.user == user else { throw NFSError.notAllowed }
        }
        tree.updateListIfNeeded(isShown: node === tree.root)

        writer.add(0)
        switch procedure {
        case .nothing:
            break
        case .attributes:
            addAttributes(of: node, to: &writer)
        case .lookUp:
            guard try isReady(node) else { return nil }
            guard let child = find(Data(try arguments.bytes()), in: node) else {
                throw NFSError.notFound
            }
            writer.add(counted: handle(of: child))
            addAttributes(of: child, to: &writer, isOptional: true)
            addAttributes(of: node, to: &writer, isOptional: true)
        case .access:
            addAttributes(of: node, to: &writer, isOptional: true)
            // Read (1), look into (2) and run (32). All others would change something.
            let canRun = node.isFolder || node.entry.isExecutable
            writer.add(try arguments.number() & (canRun ? 0x23 : 0x03))
        case .readLink:
            addAttributes(of: node, to: &writer, isOptional: true)
            writer.add(counted: node.entry.linkTarget)
        case .read:
            let start = try arguments.long()
            let count = Int(min(try arguments.number(), 1 << 20))
            switch contents.read(node, from: start, count: count) {
            case .notYet: return nil
            case .failed(let error): throw error
            case .bytes(let bytes):
                let size = node.data.map { UInt64($0.count) } ?? UInt64(node.entry.size)
                addAttributes(of: node, to: &writer, isOptional: true)
                writer.add(
                    UInt32(bytes.count), start + UInt64(bytes.count) >= size ? 1 : 0)
                writer.add(counted: bytes)
            }
        case .list, .listWithAttributes:
            guard try isReady(node) else { return nil }
            try list(node, &arguments, to: &writer, hasAttributes: procedure == .listWithAttributes)
        case .volumeSpace:
            addAttributes(of: node, to: &writer, isOptional: true)
            // 256 GB, all of them used, and a million files. Nobody knows the real numbers.
            writer.add(long: 1 << 38, 0, 0, 1 << 20, 0, 0)
            writer.add(0)
        case .volumeInfo:
            addAttributes(of: node, to: &writer, isOptional: true)
            // The most and the preferred sizes for reading, writing and lists, and the largest file.
            writer.add(1 << 20, 1 << 20, 4096, 1 << 20, 1 << 20, 4096, 1 << 16)
            writer.add(long: 1 << 50)
            // Dates are exact to the nanosecond, and there are links.
            writer.add(0, 1, 0x1A)
        case .limits:
            addAttributes(of: node, to: &writer, isOptional: true)
            // Names have at most 255 bytes, and capital letters are kept and matter.
            writer.add(1, 255, 1, 1, 0, 1)
        }
        return writer
    }

    private func find(_ name: Data, in folder: VolumeNode) -> VolumeNode? {
        if name == Data(".".utf8) { return folder }
        if name == Data("..".utf8) { return folder.parent ?? folder }
        if let owner = folder.ownerOfAttributes(in: name) { return tree.attributeFile(of: owner) }
        return folder.child(name)
    }

    private func list(
        _ folder: VolumeNode, _ arguments: inout NFSReader, to writer: inout NFSWriter,
        hasAttributes: Bool
    ) throws {
        let start = try arguments.long()
        let version = try arguments.long()
        var limit = Int(try arguments.number())
        if hasAttributes { limit = Int(try arguments.number()) }
        guard start == 0 || version == UInt64(folder.version) else { throw NFSError.oldPosition }

        let first = [(Data(".".utf8), folder), (Data("..".utf8), folder.parent ?? folder)]
        let list = tree.list(folder)
        let count = first.count + list.count
        addAttributes(of: folder, to: &writer, isOptional: true)
        writer.add(long: UInt64(folder.version))
        // The beginning of the answer and its end count too.
        var size = 200
        var position = Int(min(start, UInt64(count)))
        while position < count {
            let (name, node) =
                if position < first.count {
                    first[position]
                } else {
                    (list[position - first.count].name, list[position - first.count])
                }
            var entry = NFSWriter()
            entry.add(1)
            entry.add(long: node.id + 1)
            entry.add(counted: name)
            entry.add(long: UInt64(position + 1))
            if hasAttributes {
                addAttributes(of: node, to: &entry, isOptional: true)
                entry.add(1)
                entry.add(counted: handle(of: node))
            }
            size += entry.bytes.count
            if size > limit { break }
            writer.add(entry)
            position += 1
        }
        writer.add(0, position == count ? 1 : 0)
    }

    private func addAttributes(
        of node: VolumeNode, to writer: inout NFSWriter, isOptional: Bool = false
    ) {
        if isOptional { writer.add(1) }
        let kind: UInt32
        let permissions: UInt32
        // Writable for the owner, or copies would be locked. The volume itself is read-only.
        switch node.entry.kind {
        case .file: (kind, permissions) = (1, node.entry.isExecutable ? 0o700 : 0o600)
        case .folder: (kind, permissions) = (2, 0o700)
        case .link: (kind, permissions) = (5, 0o755)
        }
        let size = UInt64(node.isFolder ? 4096 : max(0, node.entry.size))
        writer.add(kind, permissions, 1, user, getgid())
        writer.add(long: size, size, 0, volumeID, node.id + 1)
        let time = max(0, node.entry.modified.timeIntervalSince1970)
        let seconds = UInt32(min(time, Double(UInt32.max)))
        // macOS reads a list again only if the date of the folder has changed.
        let nanoseconds =
            UInt32((time - time.rounded(.down)) * 1e9) &+ (node.isFolder ? node.version : 0)
        for _ in 0..<3 { writer.add(seconds, nanoseconds % 1_000_000_000) }
    }
}
