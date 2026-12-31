import BackfetchCore
import BackfetchTestSupport
import Foundation
import Testing

@testable import BackfetchEngine

/// "Browse Backups in Finder", from the settings to the volume. All volumes are hidden from Finder.
@Suite(
    .ownThreads, .endsHangs, .enabled(VolumeSupport.missing) { await VolumeSupport.isThere() })
struct BrowsingTests {
    private let test: BackupJobTests
    private let backend: LiveBackend
    /// The volume leaves 4 GB free, and the disk in memory for the tests has little more than that.
    private let roomy: Scratch
    private var destination: any DestinationBackend { backend.destination(test.id) }

    init() throws {
        test = try BackupJobTests()
        var backend = try test.backend()
        roomy = try Scratch(isOnStartupDisk: true)
        backend.volumes = roomy.url.appending(path: "volumes")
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
        try await volume.waitForAccess()
        let folder = try #require(volume.folder)
        #expect(folder.lastPathComponent == "Backups on \(name)" && !volume.areSomeDamaged)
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
        try await volume.waitForAccess()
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
        #expect(problem.description.contains("enter it again in Settings."))

        try test.secrets.add("wrong", for: SecretName.recoveryKey)
        problem = try #require(try await self.problem() as? BrowseProblem)
        #expect(problem.needsKeys && problem.details == nil)
    }

    /// Such as a new login, or a disk that macOS has connected at another place. The volume goes on with what is right now.
    @Test func anOpenVolumeTakesOverNewKeys() async throws {
        let repository = try test.setUp()
        _ = try test.job.run()
        let volume = try await destination.mountBackups()
        try await volume.waitForAccess()
        let folder = try #require(volume.folder)
        let time = try MadeUpBackups.newest(in: folder)
        let file = test.scratch.url.appending(path: "new-key")
        try Data("new password".utf8).write(to: file)
        let (exit, lines) = try repository.output(
            ["key", "passwd", "--new-password-file", file.path])
        try Repository.throwIfFailed(exit, lines)
        try test.secrets.remove(SecretName.recoveryKey)
        try test.secrets.add("new password", for: SecretName.recoveryKey)
        #expect(
            try readFile(time.appending(path: "Home Folder/one.txt")) == Data("one".utf8))
        try await volume.stop()
    }

    /// As after "Edit Login…".
    @Test func anOpenVolumeFollowsTheBackupsToTheirNewAddress() async throws {
        try test.setUp()
        _ = try test.job.run()
        let volume = try await destination.mountBackups()
        try await volume.waitForAccess()
        let time = try MadeUpBackups.newest(in: try #require(volume.folder))
        let old = try #require(try await backend.settings()?.destinations.first?.destination)
        guard case .folder(let folder) = old, folder.path.hasSuffix("repo") else {
            Issue.record("Not on a disk")
            return
        }
        try FileManager.default.moveItem(
            atPath: test.scratch.path(of: "repo"), toPath: test.scratch.path(of: "moved"))
        let new = Destination.folder(
            try .init(volume: folder.volume, path: folder.path.dropLast(4) + "moved"))
        try test.saved.change { $0.changeLogin(of: test.id, to: new, isInSecondPlace: false) }
        #expect(
            try readFile(time.appending(path: "Home Folder/one.txt")) == Data("one".utf8))
        try await volume.stop()
    }

    /// Finder only says that a file cannot be read. Backfetch knows why.
    @Test func saysThatDataIsDamaged() async throws {
        try test.setUp()
        try test.scratch.write(String(repeating: "content ", count: 10_000), to: "source/two.txt")
        _ = try test.job.run()
        for pack in try test.scratch.dataFiles().keys {
            try FileManager.default.removeItem(
                atPath: test.scratch.path(of: "repo/data/" + pack))
        }
        try test.makeTidyUpDue()
        #expect(try test.job.run().damage != nil)
        let volume = try await destination.mountBackups()
        try await volume.waitForAccess()
        #expect(volume.areSomeDamaged)
        let folder = try #require(volume.folder)
        let day = try MadeUpBackups.newest(in: folder).deletingLastPathComponent()
        let texts = try MadeUpBackups.names(in: day).map { time in
            let file = day.appending(path: "\(time)/\(AboutBackup.fileName)")
            return (try? readFile(file)).map { String(decoding: $0, as: UTF8.self) }
        }
        // What the check says about the last backup is known. For the first, it would be a guess.
        #expect(texts.count == 2 && texts.compactMap(\.self).count == 1)
        #expect(texts.compactMap(\.self).first?.contains("damaged") == true)
        try await volume.stop()
    }

    @Test func aMissingLoginLeadsToTheSettings() throws {
        let problem = try #require(
            LiveDestination.browseProblem(MissingSecret.storageLogin) as? BrowseProblem)
        #expect(problem.needsKeys && problem.description.contains("Settings"))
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
        // Trying again does not help with this.
        let damage = LiveDestination.browseProblem(UnreadableBackups(others: []))
        #expect((damage as? BrowseProblem)?.needsRepair == true)
        let unreadable = RepositoryError.restic(
            .other(1), reason: "LoadRaw(<index/1b91b01e3f>): invalid data returned")
        #expect(
            (LiveDestination.browseProblem(unreadable) as? BrowseProblem)?.needsRepair == true)
        let other = LiveDestination.browseProblem(DestinationNotConnected())
        #expect(other as? DestinationNotConnected == DestinationNotConnected())
    }

    @Test func withoutBackupsOrRepositoryItSaysSo() async throws {
        try test.setUp()
        let none = try await problem()
        #expect(none is NoBackupsYet)
        let repository = test.scratch.url.appending(path: "repo")
        try FileManager.default.removeItem(at: repository)
        let gone = try #require(try await problem() as? BrowseProblem)
        #expect(
            gone.description == RepositoryError.restic(.noRepository, reason: nil).description)
        #expect(!gone.needsKeys && !gone.needsRepair)
    }

    @Test func whatACrashHasLeftIsRemovedAtTheStart() async throws {
        let old = backend.volumes.appending(path: "\(UUID().uuidString)/contents")
        try FileManager.default.createDirectory(at: old, withIntermediateDirectories: true)
        try Data("decrypted".utf8).write(to: old.appending(path: "file"))
        await backend.removeOldVolumes()
        #expect(try FileManager.default.contentsOfDirectory(atPath: backend.volumes.path) == [])
    }
}
