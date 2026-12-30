import BackfetchCore
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

/// What a shared folder needs from this Mac, without a server.
@Suite(.ownThreads) struct ShareRulesTests {
    private let scratch: Scratch
    private let share: Destination.Share
    private var parent: URL { scratch.url.appending(path: "shares") }
    private var limits: ShareLimits {
        var limits = ShareLimits()
        limits.disconnecting = 1
        return limits
    }

    init() throws {
        scratch = try Scratch()
        share = try .init(host: "nas.local", share: "backups", folder: "Backfetch", user: "me")
    }

    private func exists(_ folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.path)
    }

    private func sleeper(_ mount: ShareMount) throws -> ChildProcess {
        try mount.start(
            executable: "/bin/sleep", arguments: ["600"], environment: [:], workingDirectory: nil)
    }

    // MARK: - The folder where it is mounted

    /// Otherwise a restic that lost its server could make the folder again and save the backup on this Mac.
    @Test func theFolderStaysWhileAChildIsAlive() throws {
        let mount = try ShareMount(share: share, in: parent, limits: limits)
        let child = try sleeper(mount)
        defer { child.send(SIGKILL) }
        mount.disconnect()
        #expect(exists(mount.mountPoint))
        #expect(mkdir(mount.backupFolder, 0o700) != 0 && errno == EACCES)
        // For example by a program that removes empty folders.
        #expect(rmdir(mount.mountPoint.path) != 0 && errno == EACCES)

        // Another connection may not remove it either, also after the program that made it is gone.
        try ShareMount.removeLeftovers(in: parent, limits: limits)
        #expect(exists(mount.mountPoint))
    }

    @Test func theFolderGoesWhenEveryChildHasEnded() throws {
        let mount = try ShareMount(share: share, in: parent, limits: limits)
        let child = try sleeper(mount)
        child.send(SIGKILL)
        #expect(child.waitForExit(seconds: 60))
        mount.disconnect()
        #expect(!exists(mount.mountPoint.deletingLastPathComponent()))
    }

    /// They would not be known when the folder is removed.
    @Test func nothingStartsAfterTheEnd() throws {
        let mount = try ShareMount(share: share, in: parent, limits: limits)
        mount.disconnect()
        #expect(throws: ShareProblem.interrupted) { try sleeper(mount) }
        // No harm in saying it twice.
        mount.disconnect()
    }

    @Test func everyConnectionHasAFolderOfItsOwn() throws {
        let first = try ShareMount(share: share, in: parent, limits: limits)
        let second = try ShareMount(share: share, in: parent, limits: limits)
        #expect(first.mountPoint != second.mountPoint)
        first.disconnect()
        #expect(exists(second.mountPoint))
        second.disconnect()
    }

    /// After a restart, nobody can still be using them.
    @Test func removesTheFoldersFromBeforeTheLastRestart() throws {
        let old = parent.appending(path: "\(UUID().uuidString)")
        let empty = old.appending(path: "\(UUID().uuidString)/mount")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        try ShareMount.removeLeftovers(in: parent)
        #expect(!exists(old))

        // Never what is in them, and never what we have not made.
        try scratch.write("text", to: "shares/\(UUID().uuidString)/\(UUID().uuidString)/mount/a")
        try scratch.write("text", to: "shares/other/a")
        let before = try FileManager.default.subpathsOfDirectory(atPath: parent.path)
        try ShareMount.removeLeftovers(in: parent)
        #expect(try FileManager.default.subpathsOfDirectory(atPath: parent.path) == before)
    }

    @Test func theUsualPlaceIsInNoBackupAndNotTemporary() throws {
        let place = try ShareMount.usualParent().path
        #expect(place.hasSuffix("/0/app.backfetch.shares"))
        #expect(!place.hasPrefix(NSHomeDirectory()))
        #expect(!place.hasPrefix(FileManager.default.temporaryDirectory.path))
    }

    /// Its address looks like one of a disk, but other Macs can use it at the same time.
    @Test func aShareIsNoDisk() throws {
        let mount = try ShareMount(share: share, in: parent, limits: limits)
        defer { mount.disconnect() }
        var restic = scratch.restic()
        restic.repository = mount.repository
        #expect(Repository(restic: restic).isOnDisk)
        restic.share = mount
        #expect(!Repository(restic: restic).isOnDisk)
    }

    // MARK: - Children

    @Test func aChildThatDoesNotAnswerIsNotWaitedFor() throws {
        let mount = try ShareMount(share: share, in: parent, limits: limits)
        defer { mount.disconnect() }
        #expect(try mount.run("/bin/sleep", ["600"], limit: 1) == nil)
        #expect(throws: RepositoryError.restic(.stopped, reason: "stop")) {
            try mount.run("/bin/sleep", ["600"], limit: 600, shouldStop: { "stop" })
        }
    }

    /// A folder with many files has a long list, which does not fit into a pipe.
    @Test func aLongAnswerIsReadToTheEnd() throws {
        let mount = try ShareMount(share: share, in: parent, limits: limits)
        defer { mount.disconnect() }
        let result = try mount.run("/usr/bin/seq", ["100000"], limit: 600)
        #expect(result?.output.hasSuffix("\n100000\n") == true)
    }

    @Test(arguments: [
        "Save(<data/33f99c02dc>) returned error, retrying after 1.1s: write x: input/output error",
        // It does not try again if a file is gone, as after a restart of the server.
        "Save(<data/33f99c02dc>) failed: rename x-tmp-1 x: no such file or directory",
    ])
    func noticesThatResticHadTroubleWithTheServer(line: String) throws {
        let mount = try ShareMount(share: share, in: parent, limits: limits)
        defer { mount.disconnect() }
        var restic = try scratch.fakeRestic("echo 'Fatal: some error'")
        restic.share = mount
        _ = try restic.run([], onLine: { _ in })
        #expect(!mount.wasInterrupted)
        restic = try scratch.fakeRestic("echo '\(line)' >&2")
        restic.share = mount
        _ = try restic.run([], onLine: { _ in })
        #expect(mount.wasInterrupted)
    }

    // MARK: - Signs of life

    /// Counts how often it is asked, and answers when it is told to.
    private final class Server: Sendable {
        private let state = Mutex((asked: 0, isSilent: false))
        var asked: Int { state.withLock { $0.asked } }
        func beSilent() { state.withLock { $0.isSilent = true } }

        func ask(limit: TimeInterval) -> Bool {
            let isSilent = state.withLock { state in
                state.asked += 1
                return state.isSilent
            }
            guard isSilent else { return true }
            Thread.sleep(forTimeInterval: limit)
            return false
        }
    }

    /// Waits as long as it takes, up to a limit that only a broken program reaches.
    private func wait(until isTrue: () -> Bool) {
        let limit = ContinuousClock.now + .seconds(120)
        while !isTrue(), ContinuousClock.now < limit { usleep(20_000) }
        #expect(isTrue())
    }

    @Test func aServerThatAnswersIsAskedFromTimeToTime() {
        var limits = ShareLimits()
        limits.betweenSigns = 0.2
        limits.slowSign = 600
        let watch = ShareWatch(limits: limits)
        let server = Server()
        wait {
            #expect(!watch.isSilent { server.ask(limit: 0) })
            return server.asked >= 3
        }
        #expect(!watch.wasInterrupted)
    }

    @Test func aSilentServerIsAskedOnlyOnceAndThenGivenUp() {
        var limits = ShareLimits()
        limits.betweenSigns = 0
        limits.noSign = 1
        let watch = ShareWatch(limits: limits)
        let server = Server()
        server.beSilent()
        wait { watch.isSilent { server.ask(limit: 1) } }
        #expect(server.asked == 1)
        #expect(watch.wasInterrupted)
    }

    /// Once macOS has noticed that a server hangs, it answers at once that there is no answer.
    @Test func aServerWithoutAnswersForLongIsGivenUpAlsoIfThatIsSaidAtOnce() {
        var limits = ShareLimits()
        limits.betweenSigns = 0
        limits.noSign = 1
        let watch = ShareWatch(limits: limits)
        let start = SuspendingClock.now
        wait { watch.isSilent { false } }
        #expect(start.duration(to: .now) >= .seconds(1))
        #expect(watch.wasInterrupted)
    }

    @Test func onlyAnswersMissedInARowCount() {
        var limits = ShareLimits()
        limits.betweenSigns = 0
        // Longer than even a busy Mac needs between two answers.
        limits.noSign = 10
        let watch = ShareWatch(limits: limits)
        let asked = Mutex(0)
        let start = SuspendingClock.now
        wait {
            let isSilent = watch.isSilent {
                asked.withLock { $0 += 1 }
                return asked.withLock { $0 % 2 == 0 }
            }
            #expect(!isSilent)
            return start.duration(to: .now) >= .seconds(12)
        }
        #expect(watch.wasInterrupted)
    }

    @Test func aSlowAnswerIsAnInterruptionButNoEnd() {
        var limits = ShareLimits()
        limits.slowSign = 0
        let watch = ShareWatch(limits: limits)
        #expect(!watch.isSilent { true })
        wait { watch.wasInterrupted }
        #expect(!watch.isSilent { false })
    }

    @Test func readsTheSpaceOnTheServer() {
        let title = "Filesystem 1024-blocks Used Available Capacity Mounted on\n"
        let line = "//me@nas/My Films  2000 1500 500 75% /private/x/mount\n"
        #expect(
            FullDisk.Space(df: title + line, mountPoint: "/private/x/mount")
                == .init(free: 512_000, size: 2_048_000))
        // Without the share, the answer is about this Mac.
        #expect(FullDisk.Space(df: title + line, mountPoint: "/private/y/mount") == nil)
        #expect(FullDisk.Space(df: title, mountPoint: "/private/x/mount") == nil)
        #expect(FullDisk.Space(df: "", mountPoint: "") == nil)
    }
}
