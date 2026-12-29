import BackfetchCore
import Foundation
import Testing

@testable import BackfetchEngine

/// "Browse Backups in Finder", from the settings to the volume. All volumes are hidden from Finder.
@Suite(.ownThreads, .enabled(VolumeSupport.missing) { await VolumeSupport.isThere() })
struct BrowsingTests {
    private let test: BackupJobTests
    private let backend: LiveBackend
    private var destination: any DestinationBackend { backend.destination(test.id) }

    init() throws {
        test = try BackupJobTests()
        var backend = LiveBackend(
            root: test.root, secrets: test.secrets, restic: test.job.restic,
            cacheDirectory: test.job.cacheDirectory,
            launchJobs: LaunchJobs(
                program: try test.scratch.fakeApp(),
                folder: test.scratch.url.appending(path: "LaunchAgents"),
                launchctl: try test.scratch.fakeRestic("exit 0").executable),
            home: test.source, confirmOwner: {})
        backend.volumes = test.scratch.url.appending(path: "volumes")
        backend.hidesVolumes = true
        self.backend = backend
    }

    private func problem() async throws -> any Error {
        do {
            let volume = try await destination.mountBackups()
            try await volume.stop()
        } catch {
            #expect(!FileManager.default.fileExists(atPath: backend.volumes.path))
            return error
        }
        struct NoProblem: Error {}
        throw NoProblem()
    }

    /// Nothing that goes on with the backups is in the way, and nothing here in theirs.
    @Test func worksDuringABackupAndWhileTurnedOff() async throws {
        try test.setUp()
        _ = try test.job.run()
        try test.saved.change { $0.isTurnedOff = true }
        let name = try #require(try await backend.settings()?.destinations.first?.name)
        let store = try test.saved.createStore(of: test.id)
        let volume = try await BackupLock.held(in: store) {
            try await destination.mountBackups()
        }
        let folder = try #require(volume.folder)
        #expect(folder.lastPathComponent == "Backups on \(name)" && !volume.areSomeUnreadable)
        let time = try MadeUpBackups.newest(in: folder)
        #expect(try MadeUpBackups.names(in: time) == ["Home Folder"])
        #expect(
            try readFile(time.appending(path: "Home Folder/one.txt")) == Data("one".utf8))
        try await volume.eject()
        #expect(volume.folder == nil)
    }

    /// What the last backup has missed is in the status, and gets from there into the text file.
    @Test func namesWhatTheLastBackupHasMissed() async throws {
        try test.setUp()
        let secret = test.scratch.path(of: "source/secret.txt")
        try test.scratch.write("secret", to: "source/secret.txt")
        try #require(chmod(secret, 0) == 0)
        guard case .incomplete = try test.job.run().lastAttempt?.outcome else {
            Issue.record("the backup should be incomplete")
            return
        }
        let volume = try await destination.mountBackups()
        let time = try MadeUpBackups.newest(in: try #require(volume.folder))
        #expect(time.lastPathComponent.hasSuffix(" (incomplete)"))
        let text = String(
            decoding: try readFile(time.appending(path: AboutBackup.fileName)), as: UTF8.self)
        #expect(text.contains("\nHome Folder/secret.txt\n"), "\(text)")
        try await volume.stop()
    }

    @Test func missingKeysLeadToTheSettings() async throws {
        try test.setUp()
        _ = try test.job.run()
        try test.secrets.remove(SecretName.recoveryKey)
        var problem = try #require(try await self.problem() as? BrowseProblem)
        #expect(problem.needsKeys && problem.details == nil)
        #expect(problem.description.contains("Enter the recovery key again in Settings."))

        try test.secrets.add("wrong", for: SecretName.recoveryKey)
        problem = try #require(try await self.problem() as? BrowseProblem)
        #expect(problem.needsKeys && problem.details == nil)
    }

    @Test func aMissingLoginLeadsToTheSettings() throws {
        let problem = try #require(
            LiveDestination.browseProblem(MissingSecret.storageLogin) as? BrowseProblem)
        #expect(problem.needsKeys && problem.description.contains("enter the login again"))
    }

    /// The user reads what happened and what to do, and the words of restic only if they want to.
    @Test func theWordsOfResticAreOnlyDetails() throws {
        for error: any Error in [
            RepositoryError.restic(.other(1), reason: "dial tcp: odd"),
            RepositoryError.noAnswer(reason: "dial tcp: odd"),
            RepositoryError.unexpectedOutput("dial tcp: odd"),
            VolumeError.notMounted("dial tcp: odd"),
        ] {
            let problem = try #require(LiveDestination.browseProblem(error) as? BrowseProblem)
            #expect(problem.details == "dial tcp: odd" && !problem.needsKeys)
            #expect(!problem.description.contains("odd"))
            #expect(problem.description.localizedCaseInsensitiveContains("try again"))
        }
        let other = LiveDestination.browseProblem(DestinationNotConnected())
        #expect(other as? DestinationNotConnected == DestinationNotConnected())
    }

    @Test func withoutBackupsOrRepositoryItSaysSo() async throws {
        try test.setUp()
        let none = try await problem()
        #expect(none as? VolumeError == .noBackups)
        let repository = test.scratch.url.appending(path: "repo")
        try FileManager.default.removeItem(at: repository)
        guard case RepositoryError.restic(.noRepository, _) = try await problem() else {
            Issue.record("the repository is gone")
            return
        }
    }

    @Test func whatACrashHasLeftIsRemovedAtTheStart() async throws {
        let old = backend.volumes.appending(path: "\(UUID().uuidString)/contents")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("decrypted".utf8).write(to: old.appending(path: "file"))
        await backend.removeOldVolumes()
        #expect(try FileManager.default.contentsOfDirectory(atPath: backend.volumes.path) == [])
    }
}

extension BackupLock {
    /// While another program has the lock, as during a backup.
    fileprivate static func held<Result>(
        in store: JSONStore, _ body: () async throws -> Result
    ) async throws -> Result {
        let descriptor = open(
            store.folder.appending(path: lockFile).path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        defer { close(descriptor) }
        try #require(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
        return try await body()
    }
}
