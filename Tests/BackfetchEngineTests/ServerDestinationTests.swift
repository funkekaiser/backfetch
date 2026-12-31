import BackfetchCore
import BackfetchTestSupport
import Foundation
import Testing

@testable import BackfetchEngine

/// Keys and host keys, which need no server.
@Suite(.ownThreads)
struct SSHSetupTests {
    private let scratch: Scratch
    private let setup: SSHSetup
    private let key: URL

    init() throws {
        scratch = try Scratch()
        setup = SSHSetup(folder: scratch.url.appending(path: "it's our folder"))
        key = setup.folder.appending(path: "id_backfetch")
    }

    @Test func makesAPrivateKeyOnceAndKeepsIt() throws {
        let publicKey = try setup.publicKey()
        #expect(publicKey.hasPrefix("ssh-ed25519 "))
        let attributes = try FileManager.default.attributesOfItem(atPath: key.path)
        #expect(attributes[.posixPermissions] as? Int == 0o600)

        let before = try Data(contentsOf: key)
        #expect(try setup.publicKey() == publicKey)
        #expect(try Data(contentsOf: key) == before)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: setup.folder.path)
                == ["id_backfetch"])
    }

    @Test func neverReplacesAKeyItCannotRead() throws {
        try scratch.write("damaged", to: "it's our folder/id_backfetch")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: key.path)
        #expect(throws: SSHProblem.self) { try setup.publicKey() }
        #expect(try String(contentsOf: key, encoding: .utf8) == "damaged")
    }

    @Test func neverReplacesALinkToAKeyThatIsAway() throws {
        try FileManager.default.createDirectory(
            at: setup.folder, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: key.path, withDestinationPath: "/nonexistent/key")
        #expect(throws: POSIXFailure.self) { try setup.publicKey() }
        #expect(
            try FileManager.default.destinationOfSymbolicLink(atPath: key.path)
                == "/nonexistent/key")
    }

    @Test func scanningNothingExplainsItself() {
        // Port 1 on this Mac: nothing listens there.
        #expect(throws: SSHProblem.self) {
            try SSHSetup.scanHostKey(host: "127.0.0.1", port: 1)
        }
        #expect(throws: InvalidDestination.self) {
            try SSHSetup.scanHostKey(host: "-f/etc/passwd", port: 22)
        }
    }

    @Test func sshReadsNoSettingsFromFiles() throws {
        _ = try setup.publicKey()
        // -G prints the settings and does not connect.
        let result = try runProgram(
            "/usr/bin/ssh", ["-v", "-G"] + Destination.SFTP.sshArguments + ["example.com"],
            in: setup.folder)
        #expect(result.code == 0, "\(result.output)")
        #expect(!result.output.contains("Reading configuration data"))
        #expect(result.output.contains("stricthostkeychecking true"))
    }
}

/// The SFTP server that Linux servers have too. Without a login, it needs no network.
@Suite(.ownThreads)
struct SFTPFolderTests {
    private let scratch: Scratch

    init() throws { scratch = try Scratch() }

    private func repository(at path: String) -> Repository {
        var restic = scratch.restic()
        restic.repository = "sftp:x:\(path)"
        restic.options = ["-o", "sftp.command=/usr/libexec/sftp-server"]
        return Repository(restic: restic)
    }

    private func cause(_ body: () throws -> Void) -> KnownCause? {
        #expect(throws: RepositoryError.self, performing: body)?.knownCause
    }

    @Test func aFolderThatCannotBeUsedIsExplained() throws {
        try FileManager.default.createDirectory(
            at: scratch.url.appending(path: "closed"), withIntermediateDirectories: true)
        chmod(scratch.path(of: "closed"), 0o500)
        defer { chmod(scratch.path(of: "closed"), 0o700) }
        #expect(
            cause { _ = try repository(at: scratch.path(of: "closed/mac")).create() }
                == .folderRefused)
        // Nobody can make a folder there, on a Mac as on a Synology.
        #expect(cause { _ = try repository(at: "/volume1/mac").create() } == .folderNotMade)

        let place = scratch.path(of: "open/mac")
        let repository = repository(at: place)
        _ = try repository.create()
        chmod(place + "/locks", 0o500)
        #expect(cause { try repository.check() } == .folderRefused)
        chmod(place + "/locks", 0o700)
        chmod(place, 0)
        #expect(cause { _ = try repository.open() } == .folderRefused)
        chmod(place, 0o700)
        #expect(throws: Never.self) { try repository.open() }
    }
}

@Suite(.ownThreads, .enabled(if: Rclone.path != nil, Rclone.missing))
struct SFTPDestinationTests {
    private let scratch: Scratch
    private let setup: SSHSetup

    init() throws {
        scratch = try Scratch()
        setup = SSHSetup(folder: scratch.url.appending(path: "it's our folder"))
        try scratch.write(setup.publicKey(), to: "authorized")
        try FileManager.default.createDirectory(
            at: scratch.url.appending(path: "served"), withIntermediateDirectories: true)
    }

    private func makeKey(_ name: String) throws {
        let result = try runProgram(
            "/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", name], in: scratch.url)
        try #require(result.code == 0, "\(result.output)")
    }

    /// Starts a server with a new host key.
    private func serve() throws -> (server: DestinationTestServer, port: Int) {
        let hostKey = "host-key-\(UUID().uuidString)"
        try makeKey(hostKey)
        return try Rclone.serve(
            "sftp", ["--key", hostKey, "--authorized-keys", "authorized", "served"],
            in: scratch.url)
    }

    private func destination(
        port: Int, hostKey: SSHHostKey, path: String = "it's a/back up"
    ) throws -> Destination.SFTP {
        try .init(
            user: "me", host: "127.0.0.1", port: port, path: path, hostKey: hostKey)
    }

    private func restic(_ destination: Destination.SFTP) throws -> ResticRunner {
        try scratch.restic(for: .sftp(destination), folder: setup.folder)
    }

    /// Connects without restic, which often ends before it has passed on all that ssh wrote.
    private func sshOutput(port: Int, environment: [String: String] = [:]) throws -> String {
        try runProgram(
            "/usr/bin/ssh",
            Destination.SFTP.sshArguments + ["-p", "\(port)", "me@127.0.0.1", "-s", "sftp"],
            in: setup.folder, environment: environment
        ).output
    }

    private var servedRepository: String {
        scratch.url.appending(path: "served/it's a/back up/config").path
    }

    @Test(arguments: ["it's a/back up", "/it's a/back up"])
    func backsUpAndRestores(path: String) throws {
        let (server, port) = try serve()
        let hostKey = try SSHSetup.scanHostKey(host: "127.0.0.1", port: port)
        // Another program could put this there. It must have no effect.
        try scratch.write(
            "ProxyCommand /usr/bin/touch hijacked", to: "it's our folder/ssh_config")
        try scratch.expectWholeBackups(
            to: .sftp(destination(port: port, hostKey: hostKey, path: path)), folder: setup.folder)
        let hijacked = setup.folder.appending(path: "hijacked").path
        #expect(!FileManager.default.fileExists(atPath: hijacked))
        #expect(FileManager.default.fileExists(atPath: servedRepository))
        withExtendedLifetime(server) {}
    }

    @Test func refusesAChangedHostKey() throws {
        let (first, firstPort) = try serve()
        let confirmed = try SSHSetup.scanHostKey(host: "127.0.0.1", port: firstPort)
        let (second, port) = try serve()
        let refused = try restic(destination(port: port, hostKey: confirmed))
        #expect(try refused.run(["init"], onLine: { _ in }).code != 0)
        let reason = try sshOutput(port: port)
        #expect(reason.contains("Host key verification failed"), "\(reason)")
        #expect(!FileManager.default.fileExists(atPath: servedRepository))

        // The same server is fine once its own key is pinned, so nothing else was wrong.
        let other = try SSHSetup.scanHostKey(host: "127.0.0.1", port: port)
        #expect(other != confirmed)
        let accepted = try restic(destination(port: port, hostKey: other))
        #expect(try accepted.run(["init"], onLine: { _ in }).code == 0)
        withExtendedLifetime((first, second)) {}
    }

    @Test func doesNotUseTheAgent() throws {
        // The server accepts only a key that is in the agent, and not ours.
        try makeKey("agent-key")
        try FileManager.default.removeItem(at: scratch.url.appending(path: "authorized"))
        try FileManager.default.copyItem(
            at: scratch.url.appending(path: "agent-key.pub"),
            to: scratch.url.appending(path: "authorized"))
        // Relative, because the path of a socket has a limit of about 100 characters.
        let agent = try DestinationTestServer(
            "/usr/bin/ssh-agent", ["-D", "-a", "agent"], in: setup.folder)
        _ = try agent.waitForLog(/(SSH_AUTH_SOCK)/)
        let variables = ["SSH_AUTH_SOCK": "agent"]
        let added = try runProgram(
            "/usr/bin/ssh-add", ["../agent-key"], in: setup.folder, environment: variables)
        try #require(added.code == 0, "\(added.output)")

        let (server, port) = try serve()
        // Proof that the agent would get in, if it were asked.
        let direct = try runProgram(
            "/usr/bin/ssh",
            [
                "-v", "-F", "/dev/null", "-o", "IdentityFile=none", "-o", "BatchMode=yes",
                "-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null",
                "-p", "\(port)", "me@127.0.0.1", "-s", "sftp",
            ], in: setup.folder, environment: variables)
        #expect(direct.output.contains("Authenticated to 127.0.0.1"), "\(direct.output)")

        let hostKey = try SSHSetup.scanHostKey(host: "127.0.0.1", port: port)
        var restic = try restic(destination(port: port, hostKey: hostKey))
        restic.environment = variables
        #expect(try restic.run(["init"], onLine: { _ in }).code != 0)
        #expect(!FileManager.default.fileExists(atPath: servedRepository))
        let reason = try sshOutput(port: port, environment: variables)
        #expect(reason.contains("Permission denied"), "\(reason)")
        withExtendedLifetime((agent, server)) {}
    }
}

@Suite(.ownThreads, .enabled(if: Rclone.path != nil, Rclone.missing))
struct S3DestinationTests {
    private let scratch: Scratch

    init() throws {
        scratch = try Scratch()
        try FileManager.default.createDirectory(
            at: scratch.url.appending(path: "served"), withIntermediateDirectories: true)
    }

    private func destination(port: Int) throws -> Destination {
        .s3(
            try .init(
                endpoint: "http://127.0.0.1:\(port)", bucket: "bucket", prefix: "it's a/back up",
                region: "eu-central-1"))
    }

    private func secrets(_ secret: String) throws -> InMemorySecretStore {
        let secrets = InMemorySecretStore()
        try secrets.add("test-id", for: SecretName.s3KeyID)
        try secrets.add(secret, for: SecretName.s3Secret)
        return secrets
    }

    @Test func backsUpAndRestores() throws {
        let (server, port) = try Rclone.serve(
            "s3", ["--auth-key", "test-id,test-secret", "served"], in: scratch.url)
        let folder = scratch.url.appending(path: "app")
        try scratch.expectWholeBackups(
            to: destination(port: port), folder: folder, secrets: secrets("test-secret"))
        let config = scratch.url.appending(path: "served/bucket/it's a/back up/config")
        #expect(FileManager.default.fileExists(atPath: config.path))

        let start = Date.now
        let wrong = try scratch.restic(
            for: destination(port: port), folder: folder, secrets: secrets("wrong"))
        #expect(try wrong.run(["snapshots"], onLine: { _ in }).code != 0)
        #expect(Date.now.timeIntervalSince(start) < 10)
        withExtendedLifetime(server) {}
    }
}
