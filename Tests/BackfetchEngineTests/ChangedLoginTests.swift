import BackfetchCore
import BackfetchTestSupport
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

/// "Edit Login…", with servers that rclone plays.
@Suite(.ownThreads, .enabled(if: Rclone.path != nil, Rclone.missing))
struct ChangedLoginTests {
    private let fixture: SetupFixture
    private var scratch: Scratch { fixture.scratch }

    init() throws {
        fixture = try SetupFixture()
        for folder in ["served", "elsewhere", "empty"] {
            try FileManager.default.createDirectory(
                at: scratch.url.appending(path: folder), withIntermediateDirectories: true)
        }
    }

    /// What must be as before if nothing is saved.
    private func snapshot() throws -> [String: String?] {
        let id = try fixture.only().id
        let config = fixture.store.folder.appending(path: FileName.config)
        var all: [String: String?] = ["config": try String(contentsOf: config, encoding: .utf8)]
        for isSecond in [false, true] {
            let entries = fixture.secrets.entries(of: id, isSecond: isSecond)
            for name in SecretName.ofLogin {
                all["\(name) \(isSecond)"] = try entries.secret(for: name)
            }
        }
        all["key"] = try fixture.secrets.secret(for: SecretName.recoveryKey)
        return all
    }

    private func finish(_ destination: NewDestination) async throws -> UUID {
        let setup = fixture.setup()
        try await setup.prepare(destination)
        return try await setup.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
    }

    // MARK: A server

    /// A server with a new host key, and how to reach it.
    private func serve(_ folder: String = "served", user: String = "me") async throws
        -> (server: DestinationTestServer, login: Destination.SFTP)
    {
        try scratch.write(await fixture.setup().sshKey(), to: "authorized")
        let hostKey = "host-key-\(UUID().uuidString)"
        try output(
            of: "/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", hostKey],
            in: scratch.url)
        let (server, port) = try Rclone.serve(
            "sftp", ["--key", hostKey, "--authorized-keys", "authorized", folder], in: scratch.url)
        let key = try await fixture.setup().sshKeys(host: "127.0.0.1", port: port).server
        return (
            server,
            try .init(user: user, host: "127.0.0.1", port: port, path: "back up", hostKey: key)
        )
    }

    @Test func aServerCanMoveToAnotherAddress() async throws {
        let (old, before) = try await serve()
        let id = try await finish(.sftp(before))
        let repositoryID = try fixture.only().repositoryID
        let (new, after) = try await serve(user: "somebody-else")
        #expect(after.hostKey != before.hostKey)
        try await fixture.setup().changeLogin(of: id, to: .sftp(after), key: nil)
        #expect(try fixture.only().destination == .sftp(after))
        #expect(try fixture.only().id == id && fixture.only().repositoryID == repositoryID)
        #expect(try fixture.canOpen())
        withExtendedLifetime((old, new)) {}
    }

    @Test func withoutTheSameBackupsTheOldLoginStays() async throws {
        let (old, before) = try await serve()
        let id = try await finish(.sftp(before))
        #expect(try fixture.canOpen())
        let saved = try snapshot()
        func change(to login: Destination.SFTP, key: RecoveryKey? = nil) async throws {
            try await fixture.setup().changeLogin(of: id, to: .sftp(login), key: key)
        }
        let (empty, nothing) = try await serve("empty")
        await #expect(throws: SetupProblem.noBackupsWithLogin) { try await change(to: nothing) }
        // It stays so.
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: scratch.path(of: "empty")).isEmpty)

        // Other backups with the same key, as for a second location.
        var restic = scratch.restic(password: try fixture.savedKey.text)
        restic.repository = scratch.path(of: "elsewhere/back up")
        _ = try Repository(restic: restic).create()
        let (new, after) = try await serve("elsewhere")
        await #expect(throws: SetupProblem.otherBackupsWithLogin) { try await change(to: after) }
        await #expect(throws: SetupProblem.keyDoesNotFitWithLogin) {
            try await change(to: before, key: .random())
        }

        // Somebody else answers in its place.
        let stranger = try Destination.SFTP(
            user: "me", host: "127.0.0.1", port: before.port, path: "back up",
            hostKey: after.hostKey)
        let refused = await #expect(throws: RepositoryError.self) {
            try await change(to: stranger)
        }
        #expect([.otherServerKey, .noSession].contains(refused?.knownCause))

        #expect(try snapshot() == saved)
        #expect(try fixture.canOpen())
        withExtendedLifetime((old, empty, new)) {}
    }

    /// The same ID only shows that it is a copy, not that nothing is missing in it.
    @Test func anIncompleteCopyIsNoticedWithTheNextBackup() async throws {
        let content = Data((0..<3_000_000).map { _ in UInt8.random(in: 0...255) })
        let file = "home/Documents/a.bin"
        try scratch.write("small", to: "home/Documents/b.txt")
        try content.write(to: scratch.url.appending(path: file))
        let (old, before) = try await serve()
        let id = try await finish(.sftp(before))
        func backUp(stoppingCheck: Bool = false) throws -> Status {
            let isChecking = Mutex(false)
            return try BackupJob(installation: fixture.installation(), id: id)
                .run(
                    onProgress: { progress in
                        if progress.phase == .checking { isChecking.withLock { $0 = true } }
                    },
                    shouldStop: {
                        stoppingCheck && isChecking.withLock { $0 } ? "stopped" : nil
                    })
        }
        #expect(try backUp().lastAttempt?.outcome == .complete(vanished: []))
        // The same login again proves nothing new, and needs no check.
        try await fixture.setup().changeLogin(of: id, to: .sftp(before), key: nil)
        let store = try fixture.saved.createStore(of: id)
        let first = try #require(try store.read(Status.self, from: FileName.status))
        #expect(!first.isTidyUpDue(now: .now))

        let copy = scratch.path(of: "elsewhere/back up")
        try FileManager.default.copyItem(atPath: scratch.path(of: "served/back up"), toPath: copy)
        let packs = try FileManager.default.subpathsOfDirectory(atPath: copy + "/data")
            .filter { $0.count > 64 }
        let largest = try #require(
            try packs.max {
                let sizes = try [$0, $1].map {
                    try FileManager.default.attributesOfItem(atPath: "\(copy)/data/\($0)")[.size]
                        as? Int ?? 0
                }
                return sizes[0] < sizes[1]
            })
        try FileManager.default.removeItem(atPath: "\(copy)/data/\(largest)")

        let (new, after) = try await serve("elsewhere")
        try await fixture.setup().changeLogin(of: id, to: .sftp(after), key: nil)
        // Stopping the check does not put it off until tomorrow.
        let stopped = try backUp(stoppingCheck: true)
        #expect(stopped.damage == nil && stopped.tidyUpProblem != nil)
        #expect(stopped.isTidyUpDue(now: .now))
        let status = try backUp()
        #expect(status.damage != nil)
        guard case .incomplete = status.lastAttempt?.outcome else {
            Issue.record("expected an incomplete backup, got \(status)")
            return
        }
        withExtendedLifetime((old, new)) {}
    }

    // MARK: Cloud storage

    private static let first = S3Keys(id: "first-id", secret: "first-secret")
    private static let second = S3Keys(id: "second-id", secret: "second-secret")

    private func setUpS3() async throws -> (server: DestinationTestServer, id: UUID) {
        let (server, port) = try Rclone.serve(
            "s3",
            [
                "--auth-key", "first-id,first-secret", "--auth-key", "second-id,second-secret",
                "served",
            ],
            in: scratch.url)
        let bucket = try Destination.S3(
            endpoint: "http://127.0.0.1:\(port)", bucket: "bucket", prefix: "back up",
            region: "eu-central-1")
        return (server, try await finish(.s3(bucket, Self.first)))
    }

    /// Those that the next backup uses.
    private func keys() throws -> S3Keys {
        let secrets = try fixture.installation().connection(to: fixture.only().id).secrets
        return S3Keys(
            id: try secrets.secret(for: SecretName.s3KeyID) ?? "",
            secret: try secrets.secret(for: SecretName.s3Secret) ?? "")
    }

    @Test func newAccessKeysReplaceTheOldOnes() async throws {
        let (server, id) = try await setUpS3()
        let setup = fixture.setup()
        let saved = try snapshot()
        await #expect(throws: RepositoryError.self) {
            try await setup.changeLogin(
                of: id, to: .s3(S3Keys(id: "first-id", secret: "wrong")), key: nil)
        }
        await #expect(throws: SetupProblem.self) {
            try await setup.changeLogin(of: id, to: .s3(S3Keys(id: "a", secret: "")), key: nil)
        }
        #expect(try snapshot() == saved && keys() == Self.first)

        for new in [Self.second, Self.first] {
            try await setup.changeLogin(of: id, to: .s3(new), key: nil)
            #expect(try keys() == new && fixture.canOpen())
            // Nothing of the old login stays.
            #expect(try snapshot().values.compactMap { $0 }.count == 4)
        }
        // Even if macOS lets us read neither any more.
        let key = try fixture.savedKey
        fixture.secrets.lock(
            "s3-access-key-id-\(id.uuidString)", "s3-secret-access-key-\(id.uuidString)",
            SecretName.recoveryKey)
        await #expect(throws: KeychainFailure.self) {
            try await setup.changeLogin(of: id, to: .s3(Self.second), key: nil)
        }
        try await setup.changeLogin(of: id, to: .s3(Self.second), key: key)
        #expect(try keys() == Self.second && fixture.canOpen() && fixture.savedKey == key)
        withExtendedLifetime(server) {}
    }

    /// Whatever is there before the settings are saved does not count.
    @Test func cutShortTheOldLoginStillWorks() async throws {
        let (server, id) = try await setUpS3()
        let half = fixture.secrets.entries(of: id, isSecond: true)
        try half.add("half a login", for: SecretName.s3KeyID)
        #expect(try keys() == Self.first && fixture.canOpen())

        // The settings cannot be saved.
        let folder = fixture.store.folder.path
        chmod(folder, 0o500)
        await #expect(throws: (any Error).self) {
            try await fixture.setup().changeLogin(of: id, to: .s3(Self.second), key: nil)
        }
        chmod(folder, 0o700)
        #expect(try keys() == Self.first && fixture.canOpen())
        #expect(try half.secret(for: SecretName.s3KeyID) == nil)

        try half.add("half a login", for: SecretName.s3KeyID)
        try await fixture.setup().changeLogin(of: id, to: .s3(Self.second), key: nil)
        #expect(try keys() == Self.second && fixture.canOpen())

        // And nothing stays behind when the location is removed.
        try fixture.secrets.entries(of: id).add("left over", for: SecretName.s3Secret)
        try await fixture.backend().remove(id)
        for isSecond in [false, true] {
            for name in SecretName.ofLogin {
                let entries = fixture.secrets.entries(of: id, isSecond: isSecond)
                #expect(try entries.secret(for: name) == nil)
            }
        }
        withExtendedLifetime(server) {}
    }

    @Test func aRunningBackupIsNotDisturbed() async throws {
        let (server, id) = try await setUpS3()
        let store = try fixture.saved.createStore(of: id)
        let saved = try snapshot()
        let other = try startProcess(
            thatLocks: store.folder.appending(path: BackupLock.lockFile))
        await #expect(throws: BackupLock.Busy.self) {
            try await fixture.setup().changeLogin(of: id, to: .s3(Self.second), key: nil)
        }
        other.terminate()
        other.waitUntilExit()
        #expect(try snapshot() == saved)

        // The other way round: while it is tried, no backup begins, and it does not look like one.
        let restic = try scratch.wrappedRestic(
            """
            touch '\(scratch.path(of: "trying"))'
            while [ ! -e '\(scratch.path(of: "go-on"))' ]; do sleep 0.05; done
            """)
        let change = Task {
            try await fixture.setup(restic: restic)
                .changeLogin(of: id, to: .s3(Self.second), key: nil)
        }
        while !FileManager.default.fileExists(atPath: scratch.path(of: "trying")) {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(try !BackupLock.isHeld(in: store))
        #expect(throws: BackupLock.Busy.self) { try BackupLock.run(in: store) {} }
        try scratch.write("", to: "go-on")
        try await change.value
        #expect(try keys() == Self.second)
        withExtendedLifetime(server) {}
    }

    @Test func cancelledNothingIsSaved() async throws {
        let (server, id) = try await setUpS3()
        let saved = try snapshot()
        // It would work, but only after a while.
        let restic = try scratch.wrappedRestic(
            "touch '\(scratch.path(of: "trying"))'; trap '' INT; sleep 3")
        let change = Task {
            try await fixture.setup(restic: restic)
                .changeLogin(of: id, to: .s3(Self.second), key: nil)
        }
        while !FileManager.default.fileExists(atPath: scratch.path(of: "trying")) {
            try await Task.sleep(for: .milliseconds(20))
        }
        change.cancel()
        await #expect(throws: CancellationError.self) { try await change.value }
        #expect(try snapshot() == saved)
        withExtendedLifetime(server) {}
    }

    /// Reading alone is not enough. But whoever cannot save for another reason needs the new login even so.
    @Test(arguments: [("Access Denied.", false), ("There is no more space", true)])
    func aLoginThatMayOnlyReadIsRefused(words: String, isSaved: Bool) async throws {
        let (server, id) = try await setUpS3()
        let saved = try snapshot()
        let restic = try scratch.wrappedRestic(
            #"""
            case "$*" in *--no-lock*) ;; *)
              echo '{"message_type":"exit_error","code":1,"message":"unable to create lock in backend: \#(words)"}'
              exit 1 ;;
            esac
            """#)
        do {
            try await fixture.setup(restic: restic)
                .changeLogin(of: id, to: .s3(Self.second), key: nil)
            #expect(isSaved)
        } catch let error as RepositoryError {
            #expect(!isSaved && error.knownCause == .loginRefused)
        }
        #expect(try (snapshot() == saved) != isSaved)
        #expect(try fixture.canOpen())
        withExtendedLifetime(server) {}
    }

    @Test func aLoginOfAnotherKindIsRefused() async throws {
        let id = try await fixture.finish()
        await #expect(throws: SetupProblem.otherKindOfLogin) {
            try await fixture.setup().changeLogin(of: id, to: .s3(Self.first), key: nil)
        }
        await #expect(throws: UnknownDestination.self) {
            try await fixture.setup().changeLogin(of: UUID(), to: .s3(Self.first), key: nil)
        }
        #expect(try fixture.saved.folders().count <= 1)
    }
}
