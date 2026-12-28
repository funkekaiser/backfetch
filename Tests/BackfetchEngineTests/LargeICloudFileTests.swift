import BackfetchCore
import Darwin
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

/// iCloud-only files that do not fit on this Mac. The free space is made up: 1000 bytes, of which
/// 500 have to stay and downloads may use 425.
extension BackupJobTests {
    private static let size = 1000

    /// Names that a wrong pattern or a wrong comparison would not find, or that match others.
    private static let names = [
        "plain", "with  space", "end ", "gr\u{fc}n", "gru\u{308}n 2", "s*r", "q?k", "a[bc]d",
        "back\\slash", "$HOME", "!not", "#hash", "line\nbreak", "\u{1f600}",
    ]
    /// Each would be left out as well by a pattern that is not escaped.
    private static let neighbours = ["star", "quk", "abd", "backslash", "with space", "end"]

    private func smallMac() throws -> BackupJob {
        var job = job
        job.restic = try scratch.wrappedRestic("")
        job.iCloud = .standIn
        job.eviction.system = FileSystem(iCloudOnlyFlag: UInt32(UF_OPAQUE))
        job.eviction.evict = { _ in }
        job.freeSpace = { 1000 }
        return job
    }

    private func createLargeFile(_ name: String, size: Int = size) throws {
        try scratch.createICloudOnlyFile("source/" + name)
        #expect(truncate(scratch.path(of: "source/" + name), off_t(size)) == 0)
    }

    private func missed(_ status: Status) throws -> [MissedItem] {
        guard case .incomplete(let missed) = status.lastAttempt?.outcome else {
            Issue.record("expected incomplete, got \(status)")
            return []
        }
        return missed
    }

    /// The files in the newest snapshot, as bytes, because both spellings of "ü" are equal for Swift.
    private func filesInSnapshot(_ repository: Repository) throws -> Set<[UInt8]> {
        let snapshots = try repository.snapshots()
        let id = try #require(snapshots.max { $0.time < $1.time }).id
        let listing = Lines()
        #expect(try repository.restic.run(["ls", "--json", id], onLine: listing.add).code == 0)
        return Set(listing.all.compactMap { SnapshotFile(line: $0) }.map { Array($0.path.utf8) })
    }

    private func bytes(_ names: [String]) -> Set<[UInt8]> {
        Set(names.map { Array(scratch.path(of: "source/" + $0).utf8) })
    }

    @Test func exactlyTheFilesThatAreTooLargeAreLeftOut() throws {
        let repository = try setUp()
        for name in Self.names { try createLargeFile(name) }
        for name in Self.neighbours { try scratch.write("local", to: "source/" + name) }
        try createLargeFile("small", size: 20)

        let temporary = scratch.url.appending(path: "temporary")
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: false)
        var job = try smallMac()
        job.temporaryFolder = temporary
        let status = try job.run()
        let missed = try missed(status)
        #expect(Set(missed.map { Array($0.path.utf8) }) == bytes(Self.names))
        #expect(missed.allSatisfy { $0.reason.contains("only in iCloud") })
        #expect(status.lastComplete == nil && status.spaceFloor == nil)
        #expect(
            try filesInSnapshot(repository) == bytes(Self.neighbours + ["one.txt", "small"]))
        #expect(try repository.snapshots().map(\.isComplete) == [false])
        #expect(try FileManager.default.contentsOfDirectory(atPath: temporary.path).isEmpty)
    }

    /// Our comparison and restic's must agree: whatever we keep in the backup, restic must not read.
    @Test func filesThatAreAlreadySavedStayInTheBackup() throws {
        let repository = try setUp()
        for name in Self.names { try createLargeFile(name) }
        var roomy = try smallMac()
        roomy.freeSpace = { 1_000_000 }
        #expect(try roomy.run().lastAttempt?.outcome == .complete(vanished: []))
        #expect(try scratch.calls(of: "ls") == 0)

        // What macOS changes when it removes a local copy.
        try scratch.setICloudOnly("source/plain", false)
        try scratch.setICloudOnly("source/plain", true)
        let read = Mutex<[String]>([])
        var small = try smallMac()
        small.eviction.evict = { url in read.withLock { $0.append(url.path) } }
        #expect(try small.run().lastAttempt?.outcome == .complete(vanished: []))
        #expect(try scratch.calls(of: "ls") == 1)
        // Only what restic has read is evicted.
        #expect(read.withLock { $0 }.isEmpty)
        #expect(try filesInSnapshot(repository) == bytes(Self.names + ["one.txt"]))
    }

    /// For each of these changes, the real restic would read the file, although the size is the same.
    @Test(arguments: ["time", "nanosecond", "new file"])
    func changedFilesAreNotTakenForSaved(change: String) throws {
        let repository = try setUp()
        try createLargeFile("large")
        var roomy = try smallMac()
        roomy.freeSpace = { 1_000_000 }
        _ = try roomy.run()

        let file = scratch.path(of: "source/large")
        var info = stat()
        #expect(lstat(file, &info) == 0)
        var time = info.st_mtimespec
        switch change {
        case "time": time.tv_sec -= 10
        case "nanosecond": time.tv_nsec += time.tv_nsec == 999_999_999 ? -1 : 1
        default:
            // Under another name first, or the new one could get the same number.
            try createLargeFile("new")
            #expect(rename(scratch.path(of: "source/new"), file) == 0)
        }
        var times = [time, time]
        #expect(utimensat(AT_FDCWD, file, &times, 0) == 0)

        #expect(try missed(try smallMac().run()).map(\.path) == [file])
        #expect(try filesInSnapshot(repository) == bytes(["one.txt"]))

        // That restic agrees is the reason for this rule.
        let read = Mutex<[String]>([])
        roomy.eviction.evict = { url in read.withLock { $0.append(url.path) } }
        #expect(try roomy.run().lastAttempt?.outcome == .complete(vanished: []))
        #expect(read.withLock { $0 } == [file])
    }

    /// The backup without the large file becomes the parent. Otherwise each one would download the
    /// others again.
    @Test func otherFilesAreDownloadedOnlyOnce() throws {
        let repository = try setUp()
        #expect(try job.run().lastComplete != nil)
        try createLargeFile("large")
        try createLargeFile("small", size: 20)
        let read = Mutex<[String]>([])
        var job = try smallMac()
        job.eviction.evict = { url in read.withLock { $0.append(url.path) } }
        for _ in 1...2 {
            #expect(try missed(try job.run()).map(\.path) == [scratch.path(of: "source/large")])
        }
        #expect(read.withLock { $0 } == [scratch.path(of: "source/small")])
        #expect(try repository.snapshots().count { $0.isComplete } == 1)
    }

    /// A file that can never be read must not make every backup download the same files again.
    @Test func anUnreadableFileDoesNotStopTheOthersFromBeingSavedOneAfterTheOther() throws {
        try setUp()
        #expect(try job.run().lastComplete != nil)
        try scratch.write("secret", to: "source/locked")
        let locked = scratch.path(of: "source/locked")
        #expect(chmod(locked, 0) == 0)
        try createLargeFile("a", size: 300)
        try createLargeFile("b", size: 200)
        let read = Mutex<[String]>([])
        var job = try smallMac()
        job.eviction.evict = { url in read.withLock { $0.append(url.lastPathComponent) } }
        #expect(
            Set(try missed(try job.run()).map(\.path)) == [locked, scratch.path(of: "source/a")])
        for _ in 1...2 { #expect(try missed(try job.run()).map(\.path) == [locked]) }
        #expect(read.withLock { $0 } == ["b", "a"])
    }

    /// Then restic has no parent and would download everything.
    @Test func ifTheParentCannotBeReducedLargeFilesCountAsNotSaved() throws {
        try setUp()
        try createLargeFile("large")
        var roomy = try smallMac()
        roomy.freeSpace = { 1_000_000 }
        #expect(try roomy.run().lastAttempt?.outcome == .complete(vanished: []))
        try overwriteKeepingTime(scratch.path(of: "source/one.txt"), "two")
        var small = try smallMac()
        small.restic = try scratch.wrappedRestic(
            "if [ $command = rewrite ]; then echo 'Fatal: damaged' >&2; exit 1; fi")
        #expect(try missed(try small.run()).map(\.path) == [scratch.path(of: "source/large")])
        #expect(try scratch.calls(of: "rewrite") == 1)
    }

    /// Two that fit only one after the other are saved by two backups.
    @Test func filesThatDoNotFitTogetherAreSavedOneAfterTheOther() throws {
        try setUp()
        try createLargeFile("a", size: 300)
        try createLargeFile("b", size: 200)
        let job = try smallMac()
        #expect(try missed(try job.run()).map(\.path) == [scratch.path(of: "source/a")])
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
    }

    /// With less free space than has to stay free, everything that is on this Mac is still saved.
    @Test func aNearlyFullMacStillSavesLocalFiles() throws {
        let repository = try setUp()
        try createLargeFile("cloud", size: 1)
        var status = Status()
        status.spaceFloor = 2000
        try store.write(status, to: FileName.status)
        #expect(
            try missed(try smallMac().run()).map(\.path) == [scratch.path(of: "source/cloud")])
        #expect(try filesInSnapshot(repository) == bytes(["one.txt"]))
    }

    /// An empty file needs no space, so there is no reason to stop.
    @Test func aNearlyFullMacDoesNotFailBecauseOfAnEmptyFile() throws {
        let repository = try setUp()
        try createLargeFile("empty", size: 0)
        for _ in 1...2 {
            var status = Status()
            status.spaceFloor = 2000
            try store.write(status, to: FileName.status)
            #expect(try smallMac().run().lastAttempt?.outcome == .complete(vanished: []))
        }
        #expect(try filesInSnapshot(repository) == bytes(["empty", "one.txt"]))
    }

    /// Otherwise it would be worked out again after a crash, from the space that is left by then.
    @Test func theFloorIsSavedBeforeResticStarts() throws {
        try setUp()
        try createLargeFile("small", size: 20)
        let copy = scratch.path(of: "status during backup")
        var job = try smallMac()
        job.restic = try scratch.wrappedRestic(
            "if [ $command = backup ]; then cp '\(store.folder.path)/status.json' '\(copy)'; fi")
        _ = try job.run()
        let saved = try JSONStore(folder: scratch.url)
            .read(Status.self, from: "status during backup")
        #expect(saved?.spaceFloor == 500)
    }

    /// Exclusions do not apply to a source itself.
    @Test func aSourceThatIsTooLargeIsLeftOutToo() throws {
        let repository = try setUp()
        try scratch.createICloudOnlyFile("large")
        let large = scratch.path(of: "large")
        #expect(truncate(large, 1000) == 0)
        var changed = try configuration()
        changed.sources.append(large)
        try save(changed)
        #expect(try missed(try smallMac().run()).map(\.path) == [large])
        #expect(try filesInSnapshot(repository) == bytes(["one.txt"]))

        changed.sources = [large]
        try save(changed)
        guard case .failed(let reason) = try smallMac().run().lastAttempt?.outcome else {
            Issue.record("expected a failure")
            return
        }
        #expect(reason.contains(large) && reason.contains("only in iCloud"))
    }

    /// Far more than fits into the arguments of a program, which is 1 MB.
    @Test func aLongListIsNoProblem() throws {
        let repository = try setUp()
        let folder = String(repeating: "long name ", count: 20)
        let names = (0..<1200).map { "\(folder)/\(folder)/\(folder)/\(folder)/\($0)" }
        for name in names { try createLargeFile(name) }
        try #require(names.reduce(0) { $0 + $1.utf8.count } > 950_000)
        #expect(try missed(try smallMac().run()).count == names.count)
        #expect(try filesInSnapshot(repository) == bytes(["one.txt"]))

        var roomy = try smallMac()
        roomy.freeSpace = { 1_000_000 }
        #expect(try roomy.run().lastAttempt?.outcome == .complete(vanished: []))
        let lookups = try scratch.calls(of: "ls")
        #expect(try smallMac().run().lastAttempt?.outcome == .complete(vanished: []))
        #expect(try filesInSnapshot(repository) == bytes(names + ["one.txt"]))
        // One list is much quicker than asking for the files.
        #expect(try scratch.calls(of: "ls") == lookups + 1)
    }

    /// Files that cannot be looked up count as not saved.
    @Test func aDamagedPartOfTheParentDoesNotStopTheBackup() throws {
        let repository = try setUp()
        try createLargeFile("large")
        var roomy = try smallMac()
        roomy.freeSpace = { 1_000_000 }
        _ = try roomy.run()
        var small = try smallMac()
        small.restic = try scratch.wrappedRestic(
            "if [ $command = ls ]; then echo 'Fatal: tree is damaged' >&2; exit 1; fi")
        #expect(try missed(try small.run()).map(\.path) == [scratch.path(of: "source/large")])
        #expect(try filesInSnapshot(repository) == bytes(["one.txt"]))
    }

    @Test func lookingUpFilesCanBeStopped() throws {
        let repository = try setUp()
        _ = try job.run()
        try createLargeFile("large")
        let marker = scratch.path(of: "waiting")
        var small = try smallMac()
        small.restic = try scratch.wrappedRestic(
            """
            if [ $command = ls ]; then
              trap 'exit 130' INT
              touch '\(marker)'
              i=0; while [ $i -lt 300 ]; do sleep 0.1; i=$((i+1)); done
            fi
            """)
        let status = try small.run(shouldStop: {
            FileManager.default.fileExists(atPath: marker) ? "You stopped it." : nil
        })
        #expect(status.lastAttempt?.outcome == .failed(reason: "You stopped it."))
        #expect(try scratch.calls(of: "backup") == 0)
        #expect(try repository.snapshots().count == 1)
    }
}
