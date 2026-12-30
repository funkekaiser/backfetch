import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

/// A real SMB server on this Mac, reachable only from here, with a made-up user. It ends with this object, and also if the
/// tests are killed, because it then reads the end of its input.
final class SambaServer: Sendable {
    /// The folder with Samba, from `TEST_SAMBA` or Homebrew.
    static let samba: URL? = {
        let own = ProcessInfo.processInfo.environment["TEST_SAMBA"]
        return (own.map { [$0] } ?? ["/opt/homebrew/opt/samba", "/usr/local/opt/samba"])
            .map { URL(filePath: $0) }
            .first { FileManager.default.isExecutableFile(atPath: program(in: $0)) }
    }()
    static let missing: Comment =
        "Samba is not installed (brew install samba, or TEST_SAMBA=<its folder>)"

    /// New ones for each server. macOS also tries logins that it has stored, and a connection that was cut off can leave its
    /// one there.
    let user = "made-up-\(UUID().uuidString.prefix(8).lowercased())"
    let password = "made-up password: @/ü \(UUID().uuidString)"

    let port: Int
    private let folder: URL
    private let process = Mutex<ChildProcess?>(nil)

    private static func program(in samba: URL) -> String {
        samba.appending(path: "sbin/samba-dot-org-smbd").path
    }

    /// Starts it.
    ///
    /// - Parameters:
    ///   - shares: their names and folders.
    ///   - refused: the name of files that nobody can make.
    init(shares: [String: URL], readOnly: Set<String> = [], refused: String = "") throws {
        // Samba makes sockets in it, whose paths have to be short.
        var template = Array("/private/tmp/backfetch-samba-XXXXXX".utf8CString)
        let path = try #require(mkdtemp(&template)).withMemoryRebound(to: CChar.self, capacity: 1) {
            String(cString: $0)
        }
        folder = URL(filePath: path)
        port = try Self.freePort()
        try writeSettings(shares, readOnly: readOnly, refused: refused)
        try buildHelper()
        try addUser()
        try start()
    }

    deinit {
        thaw()
        kill()
        try? FileManager.default.removeItem(at: folder)
    }

    func start() throws {
        let process = try ChildProcess(
            executable: Self.program(in: try #require(Self.samba)),
            arguments: ["-F", "-s", settings], environment: ["DYLD_INSERT_LIBRARIES": helper],
            workingDirectory: nil)
        self.process.withLock { $0 = process }
        let limit = ContinuousClock.now + .seconds(60)
        while !isListening {
            guard !process.waitForExit(seconds: 0.1), ContinuousClock.now < limit else {
                throw DestinationTestFailure("Samba did not start")
            }
        }
    }

    /// Like a server that crashes or loses its power: at once, with all connections.
    func kill() {
        guard let process = process.withLock({ $0 }) else { return }
        signal(SIGKILL)
        process.send(SIGKILL)
        _ = process.waitForExit(seconds: 60)
        self.process.withLock { $0 = nil }
    }

    /// Like a server that hangs: connections stay, but nothing is answered.
    func freeze() { signal(SIGSTOP) }
    func thaw() { signal(SIGCONT) }

    /// Like a server whose disks have to start first: it accepts the login, and then says nothing more until this is false.
    func setSlowAfterLogin(_ isSlow: Bool) throws {
        if isSlow {
            try Data().write(to: waiting)
        } else {
            try FileManager.default.removeItem(at: waiting)
        }
    }
    private var waiting: URL { folder.appending(path: "waiting") }

    /// To the process and the one that it makes for each connection.
    private func signal(_ signal: Int32) {
        guard process.withLock({ $0 != nil }),
            let text = try? String(contentsOf: folder.appending(path: "smbd.pid"), encoding: .utf8),
            let id = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), id > 1
        else { return }
        Darwin.kill(-id, signal)
    }

    private var settings: String { folder.appending(path: "smb.conf").path }
    private var helper: String { folder.appending(path: "mkdir.dylib").path }

    private func writeSettings(
        _ shares: [String: URL], readOnly: Set<String>, refused: String
    ) throws {
        for name in ["private", "lock", "state", "cache", "rpc"] {
            try FileManager.default.createDirectory(
                at: folder.appending(path: name), withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700])
        }
        try Data("\(NSUserName()) = \(user)\n".utf8)
            .write(to: folder.appending(path: "users"))
        var text = """
            [global]
            netbios name = BACKFETCHTEST
            interfaces = 127.0.0.1
            bind interfaces only = yes
            smb ports = \(port)
            disable netbios = yes
            security = user
            map to guest = never
            username map = \(folder.path)/users
            passdb backend = tdbsam:\(folder.path)/private/passdb.tdb
            private dir = \(folder.path)/private
            lock directory = \(folder.path)/lock
            state directory = \(folder.path)/state
            cache directory = \(folder.path)/cache
            ncalrpc dir = \(folder.path)/rpc
            pid directory = \(folder.path)
            log file = \(folder.path)/log
            rpc start on demand helpers = no
            load printers = no
            printing = bsd
            printcap name = /dev/null
            disable spoolss = yes
            usershare max shares = 0
            server min protocol = SMB2
            # What a NAS sets for Macs.
            vfs objects = catia fruit streams_xattr
            fruit:metadata = stream
            fruit:posix_rename = yes
            veto files = /\(refused)/

            """
        for (name, place) in shares {
            text += """
                [\(name)]
                path = \(place.path)
                read only = \(readOnly.contains(name) ? "yes" : "no")
                # For setSlowAfterLogin.
                root preexec = /bin/sh -c 'while [ -e \(waiting.path) ]; do /bin/sleep 0.1; done'

                """
        }
        try Data(text.utf8).write(to: URL(filePath: settings))
    }

    /// Without it, Samba 4.25 cannot make folders as a normal user on macOS: it renames each over a placeholder that
    /// nobody may write to, and macOS refuses that.
    private func buildHelper() throws {
        let source = folder.appending(path: "mkdir.c")
        try Data(
            """
            #include <sys/stat.h>
            static int make(int fd, const char *path, mode_t mode) {
                return mkdirat(fd, path, mode ? mode : 0700);
            }
            __attribute__((used, section("__DATA,__interpose")))
            static struct { const void *replacement, *original; } pair = { make, mkdirat };
            """.utf8
        ).write(to: source)
        try run("/usr/bin/xcrun", ["clang", "-dynamiclib", "-o", helper, source.path])
    }

    private func addUser() throws {
        try run(
            try #require(Self.samba).appending(path: "bin/pdbedit").path,
            ["-s", settings, "-a", "-u", NSUserName(), "-t"],
            input: "\(password)\n\(password)\n")
    }

    private func run(_ program: String, _ arguments: [String], input: String = "") throws {
        let result = try runForDestinationTest(
            program, arguments, in: folder, environment: ["HOME": folder.path], input: input)
        guard result.code == 0 else { throw DestinationTestFailure(result.output) }
    }

    private static func address(port: Int) -> sockaddr_in {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return address
    }

    private static func with<T>(
        _ address: inout sockaddr_in, _ body: (UnsafeMutablePointer<sockaddr>, inout socklen_t) -> T
    ) -> T {
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        return withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, &size) }
        }
    }

    static func freePort() throws -> Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(descriptor) }
        var address = address(port: 0)
        try #require(with(&address) { bind(descriptor, $0, $1) } == 0)
        try #require(with(&address) { getsockname(descriptor, $0, &$1) } == 0)
        return Int(in_port_t(bigEndian: address.sin_port))
    }

    private var isListening: Bool {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(descriptor) }
        var address = Self.address(port: port)
        return Self.with(&address) { connect(descriptor, $0, $1) } == 0
    }
}
