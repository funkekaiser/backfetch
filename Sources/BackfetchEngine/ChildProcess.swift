import Darwin
import Foundation
import Synchronization

/// A running program with pipes for its three streams.
///
/// Not `Foundation.Process`, because that changes the spelling of arguments: it splits "ü" into
/// letter and accent, and restic then does not recognise the name.
final class ChildProcess: Sendable {
    let input: FileHandle
    let output: FileHandle
    let errors: FileHandle

    private let id: pid_t
    /// The status from `waitpid`, or nil while the program runs. Signals are sent while holding the
    /// lock, so that they can never reach another program that got the same process ID later.
    private let status = Mutex<Int32?>(nil)
    private let ended = DispatchSemaphore(value: 0)

    /// Starts the program. It gets exactly these arguments and variables, and no open files except
    /// the pipes.
    ///
    /// - Parameter signature: if there is one, the program is checked before it runs. If it is another one, it never runs
    ///   and this throws.
    init(
        executable: String, arguments: [String], environment: [String: String],
        workingDirectory: String?, signature: ResticSignature? = nil
    ) throws {
        let (stdin, stdout, stderr) = (Pipe(), Pipe(), Pipe())
        input = stdin.fileHandleForWriting
        output = stdout.fileHandleForReading
        errors = stderr.fileHandleForReading

        var actions: posix_spawn_file_actions_t?
        try Self.check(posix_spawn_file_actions_init(&actions), "posix_spawn_file_actions_init")
        defer { posix_spawn_file_actions_destroy(&actions) }
        let streams = [
            stdin.fileHandleForReading, stdout.fileHandleForWriting, stderr.fileHandleForWriting,
        ]
        for (number, handle) in streams.enumerated() {
            try Self.check(
                posix_spawn_file_actions_adddup2(&actions, handle.fileDescriptor, Int32(number)),
                "posix_spawn_file_actions_adddup2")
        }
        if let workingDirectory {
            try Self.check(
                posix_spawn_file_actions_addchdir_np(&actions, workingDirectory),
                "posix_spawn_file_actions_addchdir_np")
        }

        var attributes: posix_spawnattr_t?
        try Self.check(posix_spawnattr_init(&attributes), "posix_spawnattr_init")
        defer { posix_spawnattr_destroy(&attributes) }
        // Signals that we ignore or block would stay ignored or blocked in the child.
        var all = sigset_t()
        var none = sigset_t()
        sigfillset(&all)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setsigmask(&attributes, &none)
        var flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        // Not the file: that can be exchanged between a check and the start.
        if signature != nil { flags |= POSIX_SPAWN_START_SUSPENDED }
        try Self.check(
            posix_spawnattr_setflags(&attributes, Int16(flags)), "posix_spawnattr_setflags")

        let variables = environment.map { "\($0.key)=\($0.value)" }
        var id: pid_t = 0
        let result = Self.withCStrings([executable] + arguments) { arguments in
            Self.withCStrings(variables) { variables in
                posix_spawn(&id, executable, &actions, &attributes, arguments, variables)
            }
        }
        try Self.check(result, "posix_spawn")
        self.id = id
        // Our copies of the child's ends. While they are open, reading would never end.
        for handle in streams { try? handle.close() }
        if let signature {
            do {
                try signature.check(id)
            } catch {
                kill(id, SIGKILL)
                Self.wait(for: id)
                throw error
            }
            kill(id, SIGCONT)
        }
        Thread.detachNewThread { self.reap() }
    }

    /// Waits until the program has ended, but not longer than this. Returns whether it has.
    func waitForExit(seconds: Double) -> Bool {
        guard ended.wait(timeout: .now() + seconds) == .success else { return false }
        ended.signal()
        return true
    }

    /// Sends a signal, unless the program has ended.
    func send(_ signal: Int32) {
        status.withLock { if $0 == nil { kill(id, signal) } }
    }

    /// The exit code, or 128 plus the signal that ended the program. Only valid after it has ended.
    var exitCode: Int32 {
        let status = status.withLock { $0 } ?? -1
        let signal = status & 0x7f
        return signal == 0 ? (status >> 8) & 0xff : 128 + signal
    }

    private func reap() {
        // First wait without removing the entry, so that the ID stays ours until we hold the lock.
        var info = siginfo_t()
        while waitid(P_PID, id_t(id), &info, WEXITED | WNOWAIT) != 0, errno == EINTR {}
        status.withLock { $0 = Self.wait(for: id) }
        ended.signal()
    }

    @discardableResult
    private static func wait(for id: pid_t) -> Int32 {
        var status: Int32 = 0
        while waitpid(id, &status, 0) < 0, errno == EINTR {}
        return status
    }

    private static func check(_ code: Int32, _ call: String) throws {
        // These functions return the error instead of setting errno.
        guard code == 0 else {
            errno = code
            throw POSIXFailure(call)
        }
    }

    private static func withCStrings<T>(
        _ strings: [String], _ body: ([UnsafeMutablePointer<CChar>?]) -> T
    ) -> T {
        let copies = strings.map { strdup($0) }
        defer { for copy in copies { free(copy) } }
        return body(copies + [nil])
    }
}
