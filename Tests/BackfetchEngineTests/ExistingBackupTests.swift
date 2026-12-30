import BackfetchCore
import BackfetchTestSupport
import Foundation
import Testing

@testable import BackfetchEngine

/// Restoring on a new Mac from the backups of another one, which may still be using them.
@Suite(.ownThreads)
struct ExistingBackupTests {
    /// Of the new Mac. The other Mac has its repository in the folder "repo".
    private let fixture: SetupFixture
    private var scratch: Scratch { fixture.scratch }
    private let key: RecoveryKey
    private var source: String { scratch.path(of: "source") }
    private var target: URL { scratch.url.appending(path: "restored") }
    private var place: NewDestination { .folder(scratch.url.appending(path: "repo")) }

    init() throws {
        fixture = try SetupFixture()
        key = try Scratch.quickRecoveryKey()
    }

    // MARK: - The other Mac

    /// Backs up as the other Mac does, and creates the repository the first time.
    @discardableResult
    private func backUpElsewhere(
        to repository: String? = nil, label: String = "complete"
    ) throws -> Snapshot {
        var restic = scratch.restic(password: key.text)
        restic.repository = repository ?? restic.repository
        restic.cacheDirectory = scratch.url.appending(path: "other-cache")
        let other = Repository(restic: restic)
        if !FileManager.default.fileExists(atPath: restic.repository + "/config") {
            try scratch.createQuickRepository(at: restic.repository)
        }
        try scratch.write("plain", to: "source/plain")
        try scratch.write("deep", to: "source/Fotos [ü]/deep")
        let known = Set(try other.snapshots().map(\.id))
        // restic only knows full seconds. Two backups in the same one would have no order.
        let time = Date.now - 3600 + 60 * Double(known.count)
        let (exit, _) = try other.output(
            ResticArguments.backup(
                sources: [source], host: "another-mac", time: time, parent: .nothing,
                exclusions: [], ignoreCtime: false))
        #expect(exit.code == 0)
        let new = try #require(try other.snapshots().first { !known.contains($0.id) })
        return try other.confirm(snapshotID: other.label(snapshotID: new.id, with: label))
    }

    /// Every file of the repository, also its locks.
    private func contents() throws -> [String: Data?] {
        let repository = scratch.path(of: "repo")
        let paths = try FileManager.default.subpathsOfDirectory(atPath: repository)
        return Dictionary(
            uniqueKeysWithValues: paths.map {
                ($0, FileManager.default.contents(atPath: "\(repository)/\($0)"))
            })
    }

    private func expectNothingIsSaved() throws {
        for name in [SecretName.recoveryKey, SecretName.s3KeyID, SecretName.s3Secret] {
            #expect(try fixture.secrets.secret(for: name) == nil)
        }
        #expect(try fixture.settings() == nil)
        for folder in [fixture.store.folder, scratch.url.appending(path: "cache")] {
            for path in FileManager.default.subpaths(atPath: folder.path) ?? [] {
                let data = FileManager.default.contents(atPath: "\(folder.path)/\(path)")
                #expect(data?.range(of: Data(key.text.utf8)) == nil, "\(path)")
            }
        }
    }

    /// Looks around in the newest backup, searches for the versions of a file, restores all of it and compares.
    private func expectRestore(from backups: any StoredBackups) async throws {
        let newest = try #require(try await backups.snapshots().first)
        #expect(newest.host == "another-mac")
        let folder = try #require(
            try await backups.files(in: newest.id, folder: source).first { $0.kind == .folder })
        #expect(
            try await backups.files(in: newest.id, folder: folder.path).map(\.path)
                == ["\(folder.path)/deep"])
        let found = try await backups.versions(
            of: "\(folder.path)/deep", in: backups.snapshots()
        ) { _ in }
        #expect(found.versions.first?.snapshot == newest && found.unsearched == 0)
        #expect(
            try await backups.restore([source], from: newest.id, into: target) { _ in }
                == .complete)
        #expect(FileManager.default.contentsEqual(atPath: source, andPath: target.path + source))
    }

    // MARK: - Restoring

    @Test func restoresWithoutSetupAndLeavesTheRepositoryAsItIs() async throws {
        let old = try backUpElsewhere(label: "incomplete")
        try scratch.write("new", to: "source/plain")
        let new = try backUpElsewhere()
        let before = try contents()

        let backups = try await fixture.setup().openExisting(place, key: key)
        let snapshots = try await backups.snapshots()
        #expect(snapshots.map(\.id) == [new.id, old.id])
        #expect(snapshots.map(\.isComplete) == [true, false])
        try await expectRestore(from: backups)
        #expect(try contents() == before)
        try expectNothingIsSaved()
    }

    /// For restic, a lock with the name of this Mac and a process that does not run here is abandoned. It can
    /// belong to a running backup of another Mac with the same name.
    @Test func neverRemovesALock() async throws {
        try backUpElsewhere()
        try scratch.writeRandomFile("source/large", megabytes: 2)
        try backUpElsewhere()
        let check = try scratch.startSlowRestic(["check", "--read-data"], password: key.text)
        defer {
            check.send(SIGKILL)
            _ = check.waitForExit(seconds: 10)
        }
        // First a lock in use, which would stop a restore that needs its own.
        let before = try contents()
        let backups = try await fixture.setup().openExisting(place, key: key)
        try await expectRestore(from: backups)
        // Its owner replaces it every 5 minutes, and on a slow Mac the test takes longer. So its name can change.
        func isLock(_ file: String) -> Bool { file.hasPrefix("locks/") }
        let after = try contents()
        #expect(after.keys.contains { isLock($0) })
        #expect(after.filter { !isLock($0.key) } == before.filter { !isLock($0.key) })

        check.send(SIGKILL)
        #expect(check.waitForExit(seconds: 10))
        let abandoned = try contents()
        #expect(abandoned.keys.contains { isLock($0) })
        try FileManager.default.removeItem(at: target)
        try await expectRestore(from: backups)
        #expect(try contents() == abandoned)
        // Proof that restic would have removed it.
        try Repository(restic: scratch.restic(password: key.text)).unlockStale()
        #expect(try !contents().keys.contains { $0.hasPrefix("locks/") })
    }

    @Test func aFinishedSetupStaysAsItIs() async throws {
        try backUpElsewhere()
        let setup = fixture.setup()
        try await setup.prepare(.folder(fixture.disk))
        _ = try await setup.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        let settings = try fixture.settings()
        let savedKey = try fixture.savedKey
        try await expectRestore(from: setup.openExisting(place, key: key))
        #expect(try fixture.settings() == settings)
        #expect(try fixture.savedKey == savedKey)
        #expect(try fixture.canOpen())
    }

    /// Somebody may look into an old backup while setup is waiting for the groups of the key.
    @Test func setupCanGoOnAfterwards() async throws {
        try backUpElsewhere()
        let setup = fixture.setup()
        try await setup.prepare(.folder(fixture.disk))
        _ = try await setup.openExisting(place, key: key)
        _ = try await setup.finishSetup(
            keyGroups: fixture.groups(), selection: Selection(), sizeLimit: nil)
        #expect(try fixture.canOpen())
    }

    // MARK: - Problems

    @Test func saysWhatIsWrongWithKeyOrPlace() async throws {
        try backUpElsewhere()
        let before = try contents()
        let setup = fixture.setup()
        // Not the words for a location in the settings: a new Mac has none, and another one has other keys there.
        await #expect(throws: SetupProblem.wrongKey) {
            try await setup.openExisting(place, key: .random())
        }
        #expect(!SetupProblem.wrongKey.description.contains("Settings"))
        await #expect(throws: SetupProblem.noBackup) {
            try await setup.openExisting(.folder(scratch.url), key: key)
        }
        await #expect {
            try await setup.openExisting(
                .folder(scratch.url.appending(path: "missing")), key: key)
        } throws: {
            "\($0)".contains("does not find this folder")
        }
        #expect(try contents() == before)
        try expectNothingIsSaved()
    }

    @Test func aDamagedBackupDoesNotHideTheOthers() async throws {
        let intact = try backUpElsewhere()
        let damaged = try backUpElsewhere()
        let file = scratch.url.appending(path: "repo/snapshots/\(damaged.id)")
        try FileManager.default.removeItem(at: file)
        try Data("damaged".utf8).write(to: file)

        let backups = try await fixture.setup().openExisting(place, key: key)
        await #expect(throws: UnreadableBackups(others: [intact])) {
            try await backups.snapshots()
        }
        #expect(
            try await backups.restore([source], from: intact.id, into: target) { _ in }
                == .complete)
    }

    @Test func missingDataMakesTheRestoreIncomplete() async throws {
        try backUpElsewhere()
        try scratch.writeRandomFile("source/large", megabytes: 20)
        let newest = try backUpElsewhere()
        let largest = try #require(try scratch.dataFiles().max { $0.value < $1.value })
        try FileManager.default.removeItem(
            at: scratch.url.appending(path: "repo/data/\(largest.key)"))

        let backups = try await fixture.setup().openExisting(place, key: key)
        let result = try await backups.restore([source], from: newest.id, into: target) { _ in }
        guard case .incomplete(let missed, .some) = result else {
            Issue.record("expected incomplete with a reason, got \(result)")
            return
        }
        #expect(missed.map(\.path) == [source + "/large"])
    }

    @Test func cancellingKeepsWhatIsRestored() async throws {
        try scratch.writeRandomFile("source-large", megabytes: 100)
        try FileManager.default.createDirectory(
            atPath: source, withIntermediateDirectories: true)
        try FileManager.default.moveItem(
            atPath: scratch.path(of: "source-large"), toPath: source + "/large")
        let snapshot = try backUpElsewhere()
        let before = try contents()
        // It takes 50 seconds, because a busy Mac can be late with the cancelling.
        let slow = try scratch.wrappedRestic(#"set -- --limit-download 2000 "$@""#)
        let backups = try await fixture.setup(restic: slow).openExisting(place, key: key)
        let (progress, report) = AsyncStream<RestoreProgress>.makeStream()
        let restore = Task {
            try await backups.restore([source], from: snapshot.id, into: target) {
                report.yield($0)
            }
        }
        for await now in progress where now.bytesDone > 0 { break }
        restore.cancel()
        await #expect(throws: CancellationError.self) { try await restore.value }
        let unfinished = RestoreResult.unfinished(target)
        #expect(FileManager.default.fileExists(atPath: unfinished.path))
        #expect(!FileManager.default.fileExists(atPath: target.path))
        #expect(try contents() == before)
    }

    // MARK: - Disks

    @Test func restoresFromADiskThatCannotBeWrittenTo() async throws {
        let mountPoint = scratch.url.appending(path: "mounted")
        let disk = try TestDisk(in: scratch.url)
        try disk.attach(at: mountPoint)
        try backUpElsewhere(to: mountPoint.path + "/Backup")
        try disk.detach()
        try disk.attach(at: mountPoint, isReadOnly: true)

        let backups = try await fixture.setup().openExisting(
            .folder(mountPoint.appending(path: "Backup")), key: key)
        try await expectRestore(from: backups)
        try disk.detach()
        await #expect(throws: DestinationNotConnected()) { try await backups.snapshots() }
        // Under another name, it is found again.
        try disk.attach(at: scratch.url.appending(path: "elsewhere"), isReadOnly: true)
        #expect(try await backups.snapshots().count == 1)
    }

    @Test func aDiskThatIsPulledOutMakesTheRestoreIncomplete() async throws {
        let mountPoint = scratch.url.appending(path: "mounted")
        let disk = try TestDisk(in: scratch.url)
        try disk.attach(at: mountPoint)
        try FileManager.default.createDirectory(
            atPath: source, withIntermediateDirectories: true)
        // Each backup adds one data file. restic reads two at a time, and can finish those that are open. All of
        // them take 24 seconds, because on a busy Mac it takes a while until the disk is gone.
        var newest: Snapshot?
        for number in 1...12 {
            try scratch.writeRandomFile("source/\(number)", megabytes: 1)
            newest = try backUpElsewhere(to: mountPoint.path + "/Backup")
        }
        let snapshot = try #require(newest)
        let slow = try scratch.wrappedRestic(#"set -- --limit-download 500 "$@""#)
        let backups = try await fixture.setup(restic: slow).openExisting(
            .folder(mountPoint.appending(path: "Backup")), key: key)
        let (progress, report) = AsyncStream<RestoreProgress>.makeStream()
        let restore = Task {
            try await backups.restore([source], from: snapshot.id, into: target) {
                report.yield($0)
            }
        }
        for await now in progress where now.totalFiles > 0 { break }
        try disk.detach()
        let result = try await restore.value
        guard case .incomplete(_, .some) = result else {
            Issue.record("expected incomplete with a reason, got \(result)")
            return
        }
    }

    // MARK: - Servers and cloud storage

    /// During a restore from one server, somebody can add another one. With the key of that, the restore would say that
    /// perhaps somebody else is in the place of the server.
    @Test func twoServersDoNotTakeEachOthersKey() throws {
        let setup = fixture.setup()
        _ = try SSHSetup(folder: fixture.store.folder).publicKey()
        let folders = try ["A", "B"].map { letter in
            let hostKey =
                "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAI\(String(repeating: letter, count: 43))"
            let server = Destination.sftp(
                try .init(
                    user: "me", host: "\(letter).example.com", port: 22, path: "a",
                    hostKey: try #require(SSHHostKey(rawValue: hostKey))))
            let runner = try setup.connection(to: server, [:]).runner(for: server, password: "x")
            return (try #require(runner?.workingDirectory), hostKey)
        }
        for (folder, hostKey) in folders {
            let known = folder.appending(path: Destination.SFTP.knownHostsFile)
            #expect(try String(contentsOf: known, encoding: .utf8).contains(hostKey))
            // Our own key is in the folder with the settings.
            let link = folder.appending(path: Destination.SFTP.keyFile)
            let key = fixture.store.folder.appending(path: Destination.SFTP.keyFile)
            #expect(link.resolvingSymlinksInPath().path == key.resolvingSymlinksInPath().path)
        }
    }

    @Test(.enabled(if: Rclone.path != nil, Rclone.missing))
    func restoresFromAServer() async throws {
        try backUpElsewhere()
        let setup = fixture.setup()
        // The backups of this Mac go to another server.
        let ours = fixture.store.folder.appending(path: Destination.SFTP.knownHostsFile)
        try Data("ours".utf8).write(to: ours)

        try runProgram(
            "/usr/bin/ssh-keygen", ["-q", "-t", "ed25519", "-N", "", "-f", "host-key"],
            in: scratch.url)
        try scratch.write(
            SSHSetup(folder: fixture.store.folder).publicKey(), to: "authorized")
        let (server, port) = try Rclone.serve(
            "sftp",
            ["--read-only", "--key", "host-key", "--authorized-keys", "authorized", "."],
            in: scratch.url)
        let keys = try await setup.sshKeys(host: "127.0.0.1", port: port)
        func place(_ path: String) throws -> NewDestination {
            .sftp(
                try .init(
                    user: "me", host: "127.0.0.1", port: port, path: path, hostKey: keys.server))
        }
        try await expectRestore(from: setup.openExisting(place("repo"), key: key))
        await #expect(throws: SetupProblem.noBackup) {
            try await setup.openExisting(place("wrong"), key: key)
        }
        #expect(try Data(contentsOf: ours) == Data("ours".utf8))
        try expectNothingIsSaved()
        withExtendedLifetime(server) {}
    }

    @Test(.enabled(if: Rclone.path != nil, Rclone.missing))
    func restoresFromCloudStorage() async throws {
        try backUpElsewhere(to: scratch.path(of: "served/bucket/Backup"))
        let (server, port) = try Rclone.serve(
            "s3", ["--read-only", "--auth-key", "test-id,test-secret", "served"], in: scratch.url)
        func storage(
            bucket: String = "bucket", _ prefix: String = "Backup", secret: String = "test-secret"
        ) throws -> NewDestination {
            .s3(
                try .init(
                    endpoint: "http://127.0.0.1:\(port)", bucket: bucket, prefix: prefix,
                    region: "eu-central-1"), S3Keys(id: "test-id", secret: secret))
        }
        let setup = fixture.setup()
        try await expectRestore(from: setup.openExisting(storage(), key: key))
        await #expect(throws: SetupProblem.noBackup) {
            try await setup.openExisting(storage("wrong"), key: key)
        }
        await #expect(throws: SetupProblem.noBackup) {
            try await setup.openExisting(storage(bucket: "wrong"), key: key)
        }
        await #expect(throws: RepositoryError.self) {
            try await setup.openExisting(storage(secret: "wrong"), key: key)
        }
        try expectNothingIsSaved()
        withExtendedLifetime(server) {}
    }
}
