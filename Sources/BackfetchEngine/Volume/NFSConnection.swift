import Darwin
import Foundation

/// One connection to our server, and what has arrived on it.
struct NFSConnection {
    struct TooLong: Error {}

    /// In bytes. Nothing that we answer needs more.
    private static let longestMessage = 1 << 20
    /// In seconds. How long the other side may leave our answers unread.
    private static let sendLimit = 5

    let descriptor: Int32
    /// Not taken as a message yet.
    private var received: [UInt8] = []

    /// Nil if whoever connected is gone again.
    init?(acceptedFrom listener: Int32) {
        descriptor = Darwin.accept(listener, nil, nil)
        guard descriptor >= 0 else { return nil }
        // Not for programs that a library may start. Ours get no open files in any case, see `ChildProcess`.
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        var on: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        setsockopt(descriptor, IPPROTO_TCP, TCP_NODELAY, &on, size)
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, size)
        var limit = timeval(tv_sec: Self.sendLimit, tv_usec: 0)
        setsockopt(
            descriptor, SOL_SOCKET, SO_SNDTIMEO, &limit, socklen_t(MemoryLayout<timeval>.size))
    }

    var waitingBytes: Int { received.count }

    /// Takes what has arrived. False at the end of the connection.
    mutating func receive(canWait: Bool) -> Bool {
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let count = recv(descriptor, &buffer, buffer.count, canWait ? 0 : MSG_DONTWAIT)
            if count < 0, errno == EINTR { continue }
            if count < 0, errno == EAGAIN, !canWait { return true }
            guard count > 0 else { return false }
            received += buffer[..<count]
            return true
        }
    }

    /// The next message, or nil if it is not complete yet. It can come in several parts, each with its size in front.
    mutating func nextMessage() throws -> [UInt8]? {
        var message: [UInt8] = []
        var position = 0
        while received.count - position >= 4 {
            let size = received[position..<(position + 4)].reduce(UInt32(0)) {
                $0 << 8 | UInt32($1)
            }
            let start = position + 4
            position = start + Int(size & 0x7FFF_FFFF)
            guard position <= Self.longestMessage else { throw TooLong() }
            guard position <= received.count else { return nil }
            message += received[start..<position]
            if size >> 31 == 1 {
                received.removeFirst(position)
                return message
            }
        }
        return nil
    }
}
