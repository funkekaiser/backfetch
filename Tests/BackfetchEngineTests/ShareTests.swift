import BackfetchCore
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine
@testable import TryShare

/// Backups to a real server on this Mac. One test after the other, because a silent server can hold up the connections
/// to others.
@Suite(.ownThreads, .serialized, .enabled(if: SambaServer.samba != nil, SambaServer.missing))
struct ShareTests {
    private let scratch: Scratch
    /// Disconnects everything and ends the servers, also after a failure.
    private let end: End
    private var parent: URL { end.parent }
    /// The shared folder, as the server sees it.
    private var served: URL { scratch.url.appending(path: "served") }
    private var repository: URL { served.appending(path: "Backfetch") }

    init() throws {
        scratch = try Scratch()
        end = End(scratch)
        try FileManager.default.createDirectory(at: served, withIntermediateDirectories: true)
    }

    // MARK: - Support

    private final class End: Sendable {
        let parent: URL
        let servers = Mutex<[SambaServer]>([])
        /// Must not be removed before the shares in it are gone.
        private let scratch: Scratch

        init(_ scratch: Scratch) {
            self.scratch = scratch
            parent = scratch.url.appending(path: "shares")
        }

        deinit {
            let servers = servers.withLock { $0 }
            // Otherwise the next step would hang.
            for server in servers { server.thaw() }
            let mounted = (try? ShareMount.connected(in: parent)) ?? []
            for folder in mounted {
                _ = try? runForDestinationTest(
                    "/sbin/umount", ["-f", folder], in: FileManager.default.temporaryDirectory)
            }
            for server in servers { server.kill() }
        }
    }

    private func serve(
        as name: String = "backups", readOnly: Bool = false, refused: String = ""
    ) throws -> SambaServer {
        let server = try SambaServer(
            shares: [name: served], readOnly: readOnly ? [name] : [], refused: refused)
        end.servers.withLock { $0.append(server) }
        return server
    }

    private func share(
        _ server: SambaServer, name: String = "backups", folder: String = "Backfetch"
    ) throws -> Destination.Share {
        try .init(
            host: "127.0.0.1", port: server.port, share: name, folder: folder, user: server.user)
    }

    private func connect(
        to share: Destination.Share, on server: SambaServer, password: String? = nil,
        limits: ShareLimits = ShareLimits()
    ) throws -> ShareMount {
        try ShareMount.connect(
            to: share, password: password ?? server.password, in: parent, limits: limits)
    }

    private func connect(
        to server: SambaServer, password: String? = nil, limits: ShareLimits = ShareLimits()
    ) throws -> ShareMount {
        try connect(to: share(server), on: server, password: password, limits: limits)
    }

    private func restic(on mount: ShareMount) -> ResticRunner {
        var restic = scratch.restic()
        restic.repository = mount.repository
        restic.share = mount
        return restic
    }

    private func mounted() throws -> [String] { try ShareMount.connected(in: parent) }

    /// Waits as long as it takes, up to a limit that only a broken program reaches.
    private func wait(
        for what: Comment, sourceLocation: SourceLocation = #_sourceLocation,
        until isTrue: () throws -> Bool
    ) throws {
        let limit = ContinuousClock.now + .seconds(240)
        while try !isTrue() {
            try #require(ContinuousClock.now < limit, what, sourceLocation: sourceLocation)
            usleep(50_000)
        }
    }

    /// The finished files with the contents of the backups, the newest first.
    private func dataFiles() throws -> [URL] {
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]
        let folder = repository.appending(path: "data")
        // Not all folders at any depth: Samba makes some for a moment, which are gone when it is their turn.
        return try FileManager.default.contentsOfDirectory(atPath: folder.path)
            .filter { $0.wholeMatch(of: /[0-9a-f]{2}/) != nil }
            .flatMap { name in
                try FileManager.default.contentsOfDirectory(atPath: folder.path + "/" + name)
                    .filter { $0.wholeMatch(of: /[0-9a-f]{64}/) != nil }
                    .map { folder.appending(path: name + "/" + $0) }
            }
            .map { file in
                (
                    file, try file.resourceValues(forKeys: keys).contentModificationDate ?? .now
                )
            }
            .sorted { $0.1 > $1.1 }.map(\.0)
    }

    private func snapshotFiles() throws -> [String] {
        try FileManager.default.contentsOfDirectory(
            atPath: repository.appending(path: "snapshots").path)
    }

    /// A backup that takes at least ten seconds, on a thread of its own.
    private final class SlowBackup: Sendable {
        private let result = Mutex<Result<ResticRunner.Exit, any Error>?>(nil)
        private let shouldStop = Mutex<String?>(nil)
        let lines = Lines()

        init(_ restic: ResticRunner, of source: String) {
            Thread.detachNewThread {
                let result = Result {
                    try restic.run(
                        ["backup", "--json", "--no-cache", "--limit-upload", "4000", source],
                        onLine: self.lines.add, shouldStop: { self.shouldStop.withLock { $0 } })
                }
                self.result.withLock { $0 = result }
            }
        }

        var isRunning: Bool { result.withLock { $0 == nil } }
        func stop(_ reason: String) { shouldStop.withLock { $0 = reason } }
        func exit() throws -> ResticRunner.Exit {
            try #require(result.withLock { $0 }).get()
        }
    }

    /// Starts a backup and returns when the server has some of its data.
    private func startSlowBackup(on mount: ShareMount) throws -> SlowBackup {
        try scratch.createQuickRepository(at: repository.path)
        try FileManager.default.createDirectory(
            at: scratch.url.appending(path: "source"), withIntermediateDirectories: true)
        for number in 0..<10 {
            try scratch.writeRandomFile("source/\(number)", megabytes: 8)
        }
        let backup = SlowBackup(restic(on: mount), of: scratch.path(of: "source"))
        try wait(for: "The backup did not begin.") {
            try #require(backup.isRunning, "\(backup.lines.all)")
            return try !dataFiles().isEmpty
        }
        return backup
    }

    /// Returns whether there is one.
    @discardableResult
    private func signal(_ signal: Int32, toResticOn mount: ShareMount) throws -> Bool {
        // Its arguments contain the place.
        try runForDestinationTest(
            "/usr/bin/pkill", ["-\(signal)", "-f", "restic.*\(mount.mountPoint.path)"],
            in: scratch.url
        ).code == 0
    }

    private func unmountByForce(_ mount: ShareMount) throws {
        let result = try runForDestinationTest(
            "/sbin/umount", ["-f", mount.mountPoint.path], in: scratch.url)
        try #require(result.code == 0, "\(result.output)")
    }

    // MARK: - Everything works

    /// macOS would take some of these characters for parts of the address. The last one is typed in the other Unicode
    /// spelling than the server has.
    @Test(arguments: [
        ("Büro & Fotos 100% #1", "Büro & Fotos 100% #1"), ("B\u{fc}ro", "Bu\u{308}ro"),
    ])
    func connectsWhateverTheNameIs(served: String, name: String) throws {
        let server = try serve(as: served)
        let mount = try connect(to: share(server, name: name), on: server)
        try mount.makeFolder()
        #expect(FileManager.default.fileExists(atPath: repository.path))
        #expect(mount.disconnect())
    }

    @Test func backsUpChecksAndRestores() throws {
        let server = try serve()
        let share = try share(server, folder: "Backups of my Mac/Backfetch")
        var mount = try connect(to: share, on: server)
        defer { mount.disconnect() }
        #expect(throws: ShareProblem.folderMissing) { try mount.look() }
        try mount.makeFolder()
        let space = try #require(mount.space())
        #expect(space.free > 0 && space.free <= space.size)

        try scratch.write("hello", to: "source/ü.txt")
        let source = scratch.path(of: "source")
        let id = try Repository(restic: restic(on: mount)).create()
        #expect(try restic(on: mount).run(["backup", source], onLine: { _ in }).code == 0)

        let first = mount.mountPoint
        mount = try mount.renewed(password: server.password)
        #expect(mount.mountPoint != first)
        #expect(!FileManager.default.fileExists(atPath: first.path))
        try mount.look()
        let repository = Repository(restic: restic(on: mount))
        #expect(try repository.open() == id)
        try repository.check()
        let snapshot = try #require(try repository.snapshots().first)
        let target = scratch.url.appending(path: "restored")
        _ = try repository.restore([source], from: snapshot.id, into: target)
        #expect(
            try String(contentsOfFile: target.path + source + "/ü.txt", encoding: .utf8) == "hello")

        #expect(!mount.wasInterrupted)
        #expect(mount.disconnect())
        #expect(try mounted().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: mount.mountPoint.path))
    }

    /// For example the app and the job, or a share that is open in Finder.
    @Test func connectionsDoNotDisturbEachOther() throws {
        let server = try serve()
        let share = try share(server)
        let first = try connect(to: share, on: server)
        let second = try connect(to: share, on: server)
        try first.makeFolder()
        first.disconnect()
        try second.look()
        second.disconnect()
        #expect(try mounted().isEmpty)
    }

    // MARK: - What can be wrong from the start

    @Test func namesWhatIsWrong() throws {
        let server = try serve()
        #expect(throws: ShareProblem.noSuchShare("other")) {
            try connect(to: share(server, name: "other"), on: server)
        }
        let port = try SambaServer.freePort()
        #expect(throws: ShareProblem.notOffered) {
            try connect(
                to: .init(host: "127.0.0.1", port: port, share: "a", folder: "b", user: "me"),
                on: server)
        }
        #expect(throws: ShareProblem.loginRefused) {
            try connect(to: server, password: "wrong secret")
        }
        #expect(try mounted().isEmpty)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: parent.path).count == 1)
    }

    /// If the server refuses a login, macOS tries all others that it has stored, also those of other users, and says nothing
    /// about it.
    @Test func neverCallsALoginConfirmedThatMacOSHasReplaced() throws {
        let server = try serve()
        let good = try connect(to: server)
        #expect(good.isLoginConfirmed)
        // Now macOS has a good one, as long as this is connected.
        let wrongPassword = try connect(to: server, password: "wrong secret")
        #expect(!wrongPassword.isLoginConfirmed)
        wrongPassword.disconnect()
        let wrongUser = try connect(
            to: .init(
                host: "127.0.0.1", port: server.port, share: "backups", folder: "a", user: "nobody"),
            on: server)
        #expect(!wrongUser.isLoginConfirmed)
        wrongUser.disconnect()
        good.disconnect()
        // macOS removes the good one with a normal end, but not always at once.
        do {
            let last = try connect(to: server, password: "wrong secret")
            #expect(!last.isLoginConfirmed)
            last.disconnect()
        } catch let problem as ShareProblem { #expect(problem == .loginRefused) }
    }

    @Test func noticesThatItMayNotWrite() throws {
        try FileManager.default.createDirectory(
            at: repository.appending(path: "locks"), withIntermediateDirectories: true)
        let server = try serve(readOnly: true)
        let mount = try connect(to: server)
        try mount.look()
        #expect(throws: ShareProblem.noPermission) {
            _ = try mount.run(
                "/bin/mkdir", ["-p", mount.backupFolder + "/new"], limit: 240
            ).map { if $0.code != 0 { throw ShareProblem(toolErrors: $0.errors) } }
        }
        #expect(Repository(restic: restic(on: mount)).writeRefusal == EACCES)
        mount.disconnect()

        let other = try serve(as: "other")
        let writable = try connect(to: share(other, name: "other"), on: other)
        #expect(Repository(restic: restic(on: writable)).writeRefusal == nil)
        writable.disconnect()
    }

    @Test func aStopEndsTheWaitForASilentServer() throws {
        let server = try serve()
        let share = try share(server)
        server.freeze()
        #expect(throws: RepositoryError.restic(.stopped, reason: "stop")) {
            try ShareMount.connect(
                to: share, password: server.password, in: parent, shouldStop: { "stop" })
        }
        var limits = ShareLimits()
        limits.connecting = 2
        #expect(throws: ShareProblem.silent) { try connect(to: share, on: server, limits: limits) }
        server.thaw()
        // Nothing turns up later.
        sleep(3)
        #expect(try mounted().isEmpty)
    }

    /// macOS goes on with a connection that we have given up. If its folder were gone by then, nothing could disconnect it
    /// again, and there would be one more after every try.
    @Test func aConnectionThatComesTooLateIsRemovedByTheNextOne() throws {
        let server = try serve()
        var limits = ShareLimits()
        limits.connecting = 3
        try server.setSlowAfterLogin(true)
        #expect(throws: ShareProblem.silent) { try connect(to: server, limits: limits) }
        let folder = try #require(
            try FileManager.default.subpathsOfDirectory(atPath: parent.path)
                .first { $0.hasSuffix("/mount") }, "The folder is gone.")
        try server.setSlowAfterLogin(false)
        try wait(for: "macOS did not go on, so nothing was tested.") { try !mounted().isEmpty }
        #expect(try mounted().first?.hasSuffix(folder) == true)

        try connect(to: server).disconnect()
        try wait(for: "The late connection stayed.") { try mounted().isEmpty }
    }

    // MARK: - Never a backup on this Mac

    /// restic makes missing folders, so without the rule for the folder it saved the whole backup here and ended well.
    @Test func aShareThatIsDisconnectedDuringABackupLeavesNothingOnThisMac() throws {
        let server = try serve()
        var limits = ShareLimits()
        limits.disconnecting = 0
        let mount = try connect(to: server, limits: limits)
        let backup = try startSlowBackup(on: mount)
        // Otherwise it could give up before the folder is gone, and nothing would be tested.
        try #require(try signal(SIGSTOP, toResticOn: mount))
        defer { _ = try? signal(SIGCONT, toResticOn: mount) }
        try unmountByForce(mount)
        #expect(!mount.disconnect())
        try signal(SIGCONT, toResticOn: mount)

        try wait(for: "restic did not end.") { !backup.isRunning }
        #expect(try backup.exit().code != 0)
        #expect(try snapshotFiles().isEmpty)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: mount.mountPoint.path).isEmpty)
    }

    /// launchd ends the children of a job that crashes, but nothing does that for the app and in Terminal.
    @Test func neitherDoesTheResticOfACrashedProgram() throws {
        let server = try serve()
        let share = try share(server)
        try scratch.createQuickRepository(at: repository.path)
        try scratch.writeRandomFile("source", megabytes: 80)
        var crashed: ShareMount? = try connect(to: share, on: server)
        let mountPoint = try #require(crashed).mountPoint
        let restic = scratch.restic()
        let child = try #require(crashed).start(
            executable: restic.executable.path,
            arguments: [
                "--repo", try #require(crashed).repository, "--no-cache", "--quiet",
                "--limit-upload", "4000", "backup", scratch.path(of: "source"),
            ], environment: ["RESTIC_PASSWORD": restic.password, "HOME": scratch.url.path],
            workingDirectory: nil)
        defer { child.send(SIGKILL) }
        try wait(for: "The backup did not begin.") { try !dataFiles().isEmpty }
        // Its lock goes and the share stays, as when a program ends without a word.
        crashed = nil

        let next = try connect(to: share, on: server)
        try next.look()
        #expect(try mounted() == [next.mountPoint.path])
        try wait(for: "restic did not end.") { child.waitForExit(seconds: 0.1) }
        #expect(child.exitCode != 0)
        #expect(try snapshotFiles().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: mountPoint.path).isEmpty)
        next.disconnect()
        #expect(try mounted().isEmpty)
    }

    /// It is started in another place than for a disk.
    @Test func anotherProgramInPlaceOfResticNeverRuns() throws {
        let server = try serve()
        let mount = try connect(to: server)
        var restic = try scratch.fakeRestic("touch '\(scratch.path(of: "started"))'")
        restic.repository = mount.repository
        restic.share = mount
        restic.signature = {
            ResticSignature(requirement: #"identifier "app.backfetch.restic""#)
        }
        #expect(throws: ChangedApp.self) { try restic.run(["snapshots"], onLine: { _ in }) }
        #expect(!FileManager.default.fileExists(atPath: scratch.path(of: "started")))
        // Nothing is left that would keep it from being disconnected.
        #expect(mount.disconnect())
    }

    // MARK: - Never a backup that the server has lost

    /// Over the same connection, macOS still showed the snapshot from its memory.
    @Test func aNewConnectionNoticesThatTheServerHasLostTheBackup() throws {
        let server = try serve()
        try scratch.createQuickRepository(at: repository.path)
        try scratch.write("hello", to: "source/a.txt")
        var mount = try connect(to: server)
        defer { mount.disconnect() }
        let source = scratch.path(of: "source")
        #expect(try restic(on: mount).run(["backup", source], onLine: { _ in }).code == 0)
        let id = try #require(try Repository(restic: restic(on: mount)).snapshots().first).id

        let file = repository.appending(path: "snapshots/\(id)")
        try #require(chmod(file.path, 0o600) == 0 && truncate(file.path, 0) == 0)
        mount = try mount.renewed(password: server.password)
        #expect(throws: RepositoryError.self) {
            try Repository(restic: restic(on: mount)).confirm(snapshotID: id)
        }
    }

    /// Like a power cut at the server, which had not written everything to its disk yet. restic can end well, and the
    /// snapshot is fine. Only a check finds it, so the interruption must not go unnoticed.
    @Test func anInterruptionIsNoticedAndACheckFindsWhatIsLost() throws {
        let server = try serve()
        var mount = try connect(to: server)
        defer { mount.disconnect() }
        let backup = try startSlowBackup(on: mount)
        server.kill()
        let lost = try #require(try dataFiles().first)
        try FileManager.default.removeItem(at: lost)
        sleep(5)
        try server.start()
        try wait(for: "restic did not end.") { !backup.isRunning }
        mount = try mount.renewed(password: server.password)
        #expect(mount.wasInterrupted)

        // Then there is a backup that has lost data.
        guard try backup.exit().code == 0 else { return }
        let repository = Repository(restic: restic(on: mount))
        #expect(try repository.snapshots().count == 1)
        #expect {
            try repository.check()
        } throws: { error in
            if case RepositoryError.damaged = error { true } else { false }
        }
    }

    /// If the server is back soon, macOS connects again by itself, and restic can notice nothing.
    @Test func aCrashThatNobodyHasNoticedIsAnInterruptionToo() throws {
        let server = try serve()
        let mount = try connect(to: server)
        try mount.makeFolder()
        server.kill()
        try server.start()
        try mount.look()
        #expect(mount.disconnect())
        #expect(mount.wasInterrupted)
    }

    // MARK: - Never waiting for ever

    /// Not even SIGKILL ends a restic that waits for a silent server.
    @Test func aServerThatHangsHoldsUpNobody() throws {
        let server = try serve()
        var limits = ShareLimits()
        limits.betweenSigns = 1
        // It also counts before the server hangs, and a busy Mac is slow to answer then.
        limits.noSign = 30
        limits.stopping = 1
        limits.killing = 1
        let mount = try connect(to: server, limits: limits)
        let backup = try startSlowBackup(on: mount)
        server.freeze()
        defer { server.thaw() }
        // Without a limit, it would only end when the server answers again.
        try wait(for: "The backup did not end.") { !backup.isRunning }
        let exit = try backup.exit()
        #expect(exit.stopReason == ShareProblem.stoppedAnswering.description)
        #expect(mount.wasInterrupted)

        let start = ContinuousClock.now
        mount.disconnect(isStopping: true)
        #expect(start.duration(to: .now) < .seconds(60))
        if !exit.hasEnded {
            // Somebody is still held up there.
            #expect(FileManager.default.fileExists(atPath: mount.mountPoint.path))
        }
        server.thaw()
        try wait(for: "The share stayed connected.") { try mounted().isEmpty }
        #expect(try snapshotFiles().isEmpty)
        let folder = mount.mountPoint.path
        let left = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
        #expect(left.isEmpty)
    }

    /// While macOS disconnects by force, it does not list the share any more, but whoever touches its folder is held up,
    /// and not even SIGKILL ends that.
    @Test func disconnectingFromASilentServerHasALimit() throws {
        let server = try serve()
        var limits = ShareLimits()
        limits.disconnecting = 2
        let mount = try connect(to: server, limits: limits)
        try mount.makeFolder()
        server.freeze()
        defer { server.thaw() }
        let start = ContinuousClock.now
        #expect(!mount.disconnect())
        // Without the limit, it took 47 seconds.
        #expect(start.duration(to: .now) < .seconds(20))
        #expect(mount.wasInterrupted)
        server.thaw()
        try wait(for: "The share stayed connected.") { try mounted().isEmpty }
        #expect(FileManager.default.fileExists(atPath: mount.mountPoint.path))
    }

    /// Otherwise nobody would check a backup whose connection broke when everything seemed to be done.
    @Test func aNewConnectionKnowsOfAnInterruptionOfTheOldOne() throws {
        let server = try serve()
        var limits = ShareLimits()
        let first = try connect(to: server, limits: limits)
        let second = try first.renewed(password: server.password)
        #expect(!second.wasInterrupted)
        second.disconnect()

        // No time for the normal way, so it is disconnected by force.
        limits.disconnecting = 0
        let third = try connect(to: server, limits: limits)
        let last = try third.renewed(password: server.password)
        #expect(last.wasInterrupted)
        last.disconnect()
    }

    // MARK: - scripts/try-share.sh

    /// On a full server, there can be room for the folder but not for the file in it.
    @Test func theTrialLeavesNoFolderThatItCouldNotMark() throws {
        let server = try serve(refused: OwnFolder.marker)
        let mount = try connect(to: server)
        defer { mount.disconnect() }
        #expect(throws: (any Error).self) { try OwnFolder().make(on: mount) }
        #expect(try FileManager.default.contentsOfDirectory(atPath: served.path).isEmpty)
    }

    @Test func theTrialRemovesOnlyItsOwnFolder() throws {
        let server = try serve()
        let mount = try connect(to: server)
        defer { mount.disconnect() }
        let own = OwnFolder()
        #expect(try !own.remove(on: mount))
        try own.make(on: mount)
        let place = served.appending(path: own.name)
        try scratch.write("text", to: "served/\(own.name)/app/data/00/file")
        try scratch.write("text", to: "served/Backfetch Test/file")

        // One with this name can be there already.
        #expect(throws: (any Error).self) { try own.make(on: mount) }
        // One of somebody else, or without the file that says whose it is.
        let mark = place.appending(path: "made-by-backfetch-share-test")
        let ours = try Data(contentsOf: mark)
        try Data(UUID().uuidString.utf8).write(to: mark)
        #expect(throws: NotOurs.self) { try own.remove(on: mount) }
        try FileManager.default.removeItem(at: mark)
        #expect(throws: NotOurs.self) { try own.remove(on: mount) }
        #expect(FileManager.default.fileExists(atPath: place.path + "/app/data/00/file"))

        try ours.write(to: mark)
        // macOS remembers for a while that the file is gone.
        let next = try mount.renewed(password: server.password)
        defer { next.disconnect() }
        #expect(try own.remove(on: next))
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: served.path) == ["Backfetch Test"])
    }
}

struct TrialReportTests {
    @Test func namesNobody() throws {
        let access = try Access(lines: ["nas.local:4450", "Films", "zoe", "a+b(c"])
        #expect(access.host == "nas.local" && access.port == 4450)
        #expect(
            access.hidingNames(in: "“films” of Zoe at //zoe:a+b(c@NAS.local/Films, zoeology")
                == "“…” of … at //…:…@…/…, zoeology")
    }

    @Test func refusesMissingInput() {
        #expect(throws: (any Error).self) { try Access(lines: ["nas", "a", "b"]) }
        #expect(throws: (any Error).self) { try Access(lines: ["", "a", "b", "c"]) }
        #expect(throws: (any Error).self) { try Access(lines: ["nas", "a", "b", ""]) }
    }
}
