import BackfetchCore
import Darwin
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

/// Changes that restic does not notice, and files that change while restic reads them. In most of these
/// tests, a script changes a file right before restic starts or right after it has ended, before
/// Backfetch gets its messages. For Backfetch, the latter looks as if the file had changed while restic
/// read it.
extension BackupJobTests {
    private var cloud: String { scratch.path(of: "source/cloud") }
    private var image: String { scratch.path(of: "source/disk.dmg") }

    /// - Parameters:
    ///   - before: shell commands that run before each `restic backup`. `$count` is its number.
    ///   - after: the same for right after it.
    private func job(
        before: String = "", after: String = "", script: String = "",
        evict: @escaping @Sendable (URL) -> Void = { _ in }
    ) throws -> BackupJob {
        var job = job
        job.restic = try scratch.wrappedRestic(
            """
            overwrite() { printf "$2" | dd of="$1" conv=notrunc 2>/dev/null; }
            overwrite_keeping_time() {
              touch -r "$1" '\(scratch.path(of: "time"))'
              overwrite "$1" "$2"
              touch -r '\(scratch.path(of: "time"))' "$1"
            }
            \(script)
            if [ $command = backup ]; then
              count=$(grep -c '^backup$' '\(scratch.path(of: "calls"))')
              \(before.isEmpty ? ":" : before)
              '\(scratch.restic().executable.path)' "$@" > '\(scratch.path(of: "output"))'
              code=$?
              \(after.isEmpty ? ":" : after)
              cat '\(scratch.path(of: "output"))'
              exit $code
            fi
            """)
        job.iCloud = .standIn
        job.eviction.system = FileSystem(iCloudOnlyFlag: UInt32(UF_OPAQUE))
        job.eviction.evict = evict
        return job
    }

    /// Files that are older than the next backup, also after rounding.
    private func letTimePass() { usleep(2_100_000) }

    /// Fails the test if the size or the time is not exactly the same as before.
    func overwriteKeepingTime(_ path: String, _ text: String) throws {
        var info = stat()
        #expect(lstat(path, &info) == 0)
        let handle = try #require(FileHandle(forWritingAtPath: path))
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
        var times = [info.st_atimespec, info.st_mtimespec]
        #expect(utimensat(AT_FDCWD, path, &times, 0) == 0)
        var after = stat()
        #expect(lstat(path, &after) == 0)
        try #require(after.st_size == info.st_size)
        try #require(after.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec)
        try #require(after.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec)
    }

    private func createImage(_ path: String = "source/disk.dmg") throws {
        try scratch.write("aaaa", to: path)
        #expect(truncate(scratch.path(of: path), 12_000_000) == 0)
    }

    /// The first bytes of a file in the newest snapshot.
    private func savedStart(of path: String, in repository: Repository) throws -> String {
        let id = try #require(try repository.snapshots().max { $0.time < $1.time }).id
        let lines = Lines()
        #expect(
            try repository.restic.run(["dump", "--", id, path], onLine: lines.add).code == 0)
        return String(try #require(lines.all.first).prefix(4))
    }

    private func missedPaths(_ status: Status) -> [String]? {
        guard case .incomplete(let missed) = status.lastAttempt?.outcome else { return nil }
        return missed.map(\.path)
    }

    /// Every file that can still be restored from any snapshot.
    private func savedFiles(in repository: Repository) throws -> Set<String> {
        var files: Set<String> = []
        for snapshot in try repository.snapshots() {
            let listing = Lines()
            #expect(
                try repository.restic.run(["ls", "--json", snapshot.id], onLine: listing.add).code
                    == 0)
            files.formUnion(listing.all.compactMap { SnapshotFile(line: $0) }.map(\.path))
        }
        return files
    }

    private func tags(in repository: Repository) throws -> [[String]] {
        try repository.snapshots().map(\.tags)
    }

    private var completeTags: [String] { ["backfetch", "finished", "complete"] }
    private var complete: Status.Outcome { .complete(vanished: []) }

    // MARK: - Changes that keep size and time

    @Test func aChangeThatKeepsSizeAndTimeIsSavedWhileFilesAreInICloud() throws {
        let repository = try setUp()
        try scratch.createICloudOnlyFile("source/cloud")
        try scratch.write("same", to: "source/folder/same.txt")
        letTimePass()
        let read = Mutex<[String]>([])
        let job = try job(evict: { url in read.withLock { $0.append(url.path) } })
        #expect(try job.run().lastAttempt?.outcome == complete)

        let file = scratch.path(of: "source/one.txt")
        try overwriteKeepingTime(file, "two")
        letTimePass()
        #expect(try job.run().lastAttempt?.outcome == complete)
        #expect(try savedStart(of: file, in: repository) == "two")
        #expect(try scratch.calls(of: "backup") == 2 && scratch.calls(of: "rewrite") == 1)
        // The reduced parent is gone, and the parent itself is still there.
        #expect(try tags(in: repository) == Array(repeating: completeTags, count: 2))

        // Nothing has changed since. Only what restic has read is evicted.
        #expect(try job.run().lastAttempt?.outcome == complete)
        #expect(try scratch.calls(of: "rewrite") == 1)
        #expect(read.withLock { $0 } == [cloud])
    }

    /// The parent has the new ctime with the old content, so comparing the ctime again does not help.
    @Test func aMissedChangeIsFoundEvenIfNothingIsOnlyInICloudAnyMore() throws {
        let repository = try setUp()
        try scratch.createICloudOnlyFile("source/cloud")
        letTimePass()
        let file = scratch.path(of: "source/one.txt")
        let job = try job(
            before: "if [ $count = 2 ]; then overwrite_keeping_time '\(file)' two; sleep 2; fi")
        for _ in 1...2 { #expect(try job.run().lastAttempt?.outcome == complete) }
        #expect(try savedStart(of: file, in: repository) == "one")
        try scratch.setICloudOnly("source/cloud", false)
        #expect(try job.run().lastAttempt?.outcome == complete)
        #expect(try savedStart(of: file, in: repository) == "two")
    }

    /// For example from a camera with a wrong clock. When the time has passed, it looks like that of an
    /// ordinary change, but the parent has the same.
    @Test func aChangeIsFoundIfTheTimeWasInTheFuture() throws {
        let repository = try setUp()
        try scratch.createICloudOnlyFile("source/cloud")
        let file = scratch.path(of: "source/one.txt")
        var info = stat()
        #expect(lstat(file, &info) == 0)
        info.st_mtimespec.tv_sec += 12
        var times = [info.st_atimespec, info.st_mtimespec]
        #expect(utimensat(AT_FDCWD, file, &times, 0) == 0)
        let job = try job()
        _ = try job.run()
        try overwriteKeepingTime(file, "two")
        while Date.now.timeIntervalSince1970 < Double(info.st_mtimespec.tv_sec + 2) {
            usleep(100_000)
        }
        #expect(try job.run().lastAttempt?.outcome == complete)
        #expect(try savedStart(of: file, in: repository) == "two")
    }

    /// The scan has seen the old file, and restic saves the new ctime with the old content.
    @Test func aChangeBetweenTheScanAndResticIsSavedByTheNextBackup() throws {
        let repository = try setUp()
        try scratch.createICloudOnlyFile("source/cloud")
        letTimePass()
        let file = scratch.path(of: "source/one.txt")
        // The pause makes sure that restic starts in a later second than the change.
        let job = try job(
            before: "if [ $count = 2 ]; then overwrite_keeping_time '\(file)' two; sleep 2; fi")
        _ = try job.run()
        #expect(try job.run().lastAttempt?.outcome == complete)
        #expect(try scratch.calls(of: "backup") == 2)
        #expect(try savedStart(of: file, in: repository) == "one")
        #expect(try job.run().lastAttempt?.outcome == complete)
        #expect(try savedStart(of: file, in: repository) == "two")
    }

    /// The scan has passed the file already, so only the next one can find the change. That needs the time
    /// at which this one began, not the one at which it ended.
    @Test func aChangeDuringTheScanIsSavedByTheNextBackup() throws {
        let repository = try setUp()
        try scratch.createICloudOnlyFile("source/cloud")
        letTimePass()
        _ = try job().run()
        letTimePass()
        let file = scratch.path(of: "source/one.txt")
        let isChanged = Mutex(false)
        var changing = try job()
        changing.iCloud.nextEntry = { folder in
            if let entry = readdir(folder) { return entry }
            // The end of the only folder.
            isChanged.withLock { isDone in
                if !isDone { #expect(throws: Never.self) { try overwriteKeepingTime(file, "two") } }
                isDone = true
            }
            letTimePass()
            errno = 0
            return nil
        }
        #expect(try changing.run().lastAttempt?.outcome == complete)
        #expect(isChanged.withLock { $0 })
        #expect(try savedStart(of: file, in: repository) == "one")
        #expect(try job().run().lastAttempt?.outcome == complete)
        #expect(try savedStart(of: file, in: repository) == "two")
    }

    /// Nobody could tell later, because the new snapshot begins after the change. With the second mode, the
    /// scan sees the names in the folder, but nothing else.
    @Test(arguments: [0, 0o400] as [mode_t])
    func aFolderThatOnlyTheScanCannotReadIsReadInFull(mode: mode_t) throws {
        let repository = try setUp()
        try scratch.createICloudOnlyFile("source/cloud")
        try scratch.write("one", to: "source/folder/file.txt")
        letTimePass()
        let folder = scratch.path(of: "source/folder")
        let file = folder + "/file.txt"
        let job = try job(before: "chmod 755 '\(folder)'")
        _ = try job.run()
        try overwriteKeepingTime(file, "two")
        letTimePass()
        #expect(chmod(folder, mode) == 0)
        defer { chmod(folder, 0o755) }
        #expect(try job.run().lastAttempt?.outcome == complete)
        #expect(try savedStart(of: file, in: repository) == "two")
    }

    /// The script also keeps Backfetch from removing the reduced parent, as a crash would.
    @Test func aReducedParentThatIsLeftBehindIsHarmless() throws {
        let repository = try setUp()
        try scratch.createICloudOnlyFile("source/cloud")
        letTimePass()
        _ = try job().run()
        let file = scratch.path(of: "source/one.txt")
        try overwriteKeepingTime(file, "two")
        letTimePass()
        let crashing = try job(
            script: "if [ $command = backup ] || [ $command = forget ]; then exit 1; fi")
        guard case .failed = try crashing.run().lastAttempt?.outcome else {
            Issue.record("expected a failure")
            return
        }
        let left = try repository.snapshots()
        #expect(left.count == 2 && left.count { $0.isReducedParent } == 1)
        // The recovery sheet says "restore latest". This has to be the backup.
        let latest = Lines()
        #expect(try repository.restic.run(["ls", "latest"], onLine: latest.add).code == 0)
        #expect(latest.all.contains(file))

        try makeTidyUpDue()
        #expect(try job().run().lastAttempt?.outcome == complete)
        #expect(try savedStart(of: file, in: repository) == "two")
        #expect(try tags(in: repository) == Array(repeating: completeTags, count: 2))
    }

    /// Without a tidy-up, which does not run after a failure.
    @Test func theReducedParentIsRemovedEvenIfTheBackupFails() throws {
        let repository = try setUp()
        _ = try job().run()
        try overwriteKeepingTime(scratch.path(of: "source/one.txt"), "two")
        let status = try job(script: "if [ $command = backup ]; then exit 1; fi").run()
        guard case .failed = status.lastAttempt?.outcome else {
            Issue.record("expected a failure")
            return
        }
        #expect(try scratch.calls(of: "rewrite") == 1)
        #expect(try tags(in: repository) == [completeTags])
    }

    /// Probably it is damaged. Then restic reads everything.
    @Test func ifTheParentCannotBeReducedNothingIsMissed() throws {
        let repository = try setUp()
        try scratch.createICloudOnlyFile("source/cloud")
        letTimePass()
        _ = try job().run()
        let file = scratch.path(of: "source/one.txt")
        try overwriteKeepingTime(file, "two")
        let job = try job(
            script: "if [ $command = rewrite ]; then echo 'Fatal: damaged' >&2; exit 1; fi")
        #expect(try job.run().lastAttempt?.outcome == complete)
        #expect(try savedStart(of: file, in: repository) == "two")
    }

    /// Nothing that a failed backup leaves behind may keep the disk full.
    @Test func aBackupFitsAgainAfterTheDiskWasFull() throws {
        let disk = try setUpOnSmallDisk()
        try scratch.createICloudOnlyFile("source/cloud")
        _ = try job().run()
        try scratch.writeRandomFile("source/new", megabytes: 11)
        try scratch.writeRandomFile("source/old", megabytes: 10)
        var times = [timespec(tv_sec: 1_500_000_000, tv_nsec: 0)]
        times.append(times[0])
        #expect(utimensat(AT_FDCWD, scratch.path(of: "source/old"), &times, 0) == 0)
        #expect(
            try job().run().lastAttempt?.outcome
                == .failed(reason: FullDisk.backupDisk.explanation))
        try FileManager.default.removeItem(atPath: scratch.path(of: "source/new"))
        #expect(try job().run().lastAttempt?.outcome == complete)
        withExtendedLifetime(disk) {}
    }

    /// Reading everything instead would only take long and fail as well.
    @Test func ifTheDiskIsFullWhenTheParentIsReducedResticIsNotStarted() throws {
        let disk = try setUpOnSmallDisk()
        _ = try job().run()
        try overwriteKeepingTime(scratch.path(of: "source/one.txt"), "two")
        let message = "Fatal: write: no space left on device"
        let job = try job(
            script: "if [ $command = rewrite ]; then echo '\(message)' >&2; exit 1; fi")
        let before = try scratch.calls(of: "backup")
        #expect(
            try job.run().lastAttempt?.outcome == .failed(reason: FullDisk.backupDisk.explanation))
        #expect(try scratch.calls(of: "backup") == before)
        withExtendedLifetime(disk) {}
    }

    @Test func aSourceThatIsAFileIsReadAgainToo() throws {
        let repository = try setUp()
        try scratch.createICloudOnlyFile("source/cloud")
        let file = scratch.path(of: "source/one.txt")
        var changed = try configuration()
        changed.sources = [file, cloud]
        try save(changed)
        letTimePass()
        let job = try job()
        for text in ["one", "two"] {
            try overwriteKeepingTime(file, text)
            #expect(try job.run().lastAttempt?.outcome == complete)
            #expect(try savedStart(of: file, in: repository) == text)
        }
    }

    /// Then the reduced parent contains no file at all.
    @Test func aFileIsReadAgainEvenIfItIsTheOnlySourceLeft() throws {
        let repository = try setUp()
        let file = scratch.path(of: "source/one.txt")
        var changed = try configuration()
        changed.sources = [file]
        try save(changed)
        _ = try job().run()
        try overwriteKeepingTime(file, "two")
        try scratch.createICloudOnlyFile("source/cloud")
        changed.sources.append(cloud)
        try save(changed)
        // Larger than the space that this Mac has.
        #expect(truncate(cloud, 1000) == 0)
        var job = try job()
        job.freeSpace = { 1000 }
        #expect(missedPaths(try job.run()) == [cloud])
        #expect(try savedStart(of: file, in: repository) == "two")
    }

    /// More than fits into the arguments of a program, with names that a wrong pattern would miss.
    @Test func manyChangedFilesAreAllSaved() throws {
        let repository = try setUp()
        let folder = String(repeating: "long name ", count: 20)
        let names =
            ["end ", "gru\u{308}n", "s*r", "a[bc]d", "back\\slash", "$HOME", "line\nbreak"]
            + (0..<1200).map { "\(folder)/\(folder)/\(folder)/\(folder)/\($0)" }
        for name in names {
            try scratch.createICloudOnlyFile("source/" + name)
            try scratch.setICloudOnly("source/" + name, false)
        }
        try scratch.createICloudOnlyFile("source/\(folder)/\(folder)/\(folder)/\(folder)/cloud")
        letTimePass()
        let job = try job()
        _ = try job.run()
        for name in names {
            try overwriteKeepingTime(scratch.path(of: "source/" + name), "changed")
        }
        #expect(try job.run().lastAttempt?.outcome == complete)

        let id = try #require(try repository.snapshots().max { $0.time < $1.time }).id
        let archive = Lines()
        #expect(try repository.restic.run(["dump", id, source], onLine: archive.add).code == 0)
        let text = archive.all.joined()
        #expect(text.ranges(of: "changed").count == names.count)
        #expect(text.ranges(of: "content").count == 1)
    }

    // MARK: - Files in use

    @Test func aDiskImageThatChangesIsNamedAndReadAgainByTheNextBackup() throws {
        let repository = try setUp()
        try createImage()
        let job = try job(after: "if [ $count = 1 ]; then overwrite '\(image)' bbbb; fi")
        let status = try job.run()
        #expect(missedPaths(status) == [image])
        #expect(status.lastComplete == nil)
        #expect(try scratch.calls(of: "backup") == 1)
        // The copy is kept, and the next backup is compared with it.
        #expect(try savedStart(of: image, in: repository) == "aaaa")
        #expect(try !repository.snapshots().contains(where: \.isComplete))

        #expect(try job.run().lastAttempt?.outcome == complete)
        #expect(try savedStart(of: image, in: repository) == "bbbb")
    }

    /// As encrypted containers do.
    @Test(arguments: [true, false])
    func aContainerThatSetsItsTimeBackIsNamedAndReadAgain(hasICloudFiles: Bool) throws {
        let repository = try setUp()
        if hasICloudFiles { try scratch.createICloudOnlyFile("source/cloud") }
        try createImage()
        let job = try job(
            after: "if [ $count = 1 ]; then overwrite_keeping_time '\(image)' bbbb; fi")
        #expect(missedPaths(try job.run()) == [image])
        #expect(try job.run().lastAttempt?.outcome == complete)
        #expect(try savedStart(of: image, in: repository) == "bbbb")
    }

    /// Whatever cannot be read later was saved before, and that copy has to stay.
    @Test func aSavedCopyStaysIfTheNextReadingIsWorse() throws {
        let repository = try setUp()
        try createImage()
        try scratch.write("precious", to: "source/other/precious.txt")
        try scratch.write("on a disk", to: "second/file.txt")
        var changed = try configuration()
        changed.sources.append(scratch.path(of: "second"))
        try save(changed)
        let other = scratch.path(of: "source/other")
        defer { chmod(other, 0o755) }
        let job = try job(
            before: """
                if [ $count = 2 ]; then
                  chmod 0 '\(other)' '\(image)'
                  mv '\(scratch.path(of: "second"))' '\(scratch.path(of: "unplugged"))'
                fi
                """,
            after: "if [ $count = 1 ]; then overwrite '\(image)' bbbb; fi")
        for _ in 1...2 {
            #expect(missedPaths(try job.run()) != nil)
            #expect(
                try savedFiles(in: repository) == [
                    image, scratch.path(of: "source/one.txt"), other + "/precious.txt",
                    scratch.path(of: "second/file.txt"),
                ])
        }
    }

    /// A download shifts the time of a file a little, so restic reads it once more in the next backup.
    /// An image in use must not cause that in the same one.
    @Test func newICloudOnlyFilesAreReadOnceInABackupWithAFileInUse() throws {
        try setUp()
        try createImage()
        for number in 1...5 { try scratch.createICloudOnlyFile("source/cloud\(number)") }
        let read = Mutex(0)
        let job = try job(
            after: "if [ $count = 1 ]; then overwrite '\(image)' bbbb; fi",
            evict: { url in
                read.withLock { $0 += 1 }
                var info = stat()
                guard lstat(url.path, &info) == 0 else { return }
                info.st_mtimespec.tv_nsec = (info.st_mtimespec.tv_nsec + 100) % 1_000_000_000
                var times = [info.st_atimespec, info.st_mtimespec]
                utimensat(AT_FDCWD, url.path, &times, 0)
            })
        #expect(missedPaths(try job.run()) == [image])
        #expect(read.withLock { $0 } == 5)
    }

    /// It is not in use any more, and nobody can close it.
    @Test func anImageThatIsDeletedAfterItChangedIsOnlyMentioned() throws {
        try setUp()
        try createImage()
        let job = try job(
            after: "overwrite '\(image)' bbbb",
            script: "if [ $command = ls ]; then rm '\(image)'; fi")
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: [image]))
    }

    @Test func anImageIsNotCalledDeletedIfItsWholeSourceIsGone() throws {
        try setUp()
        try createImage()
        let job = try job(
            after: "overwrite '\(image)' bbbb",
            script: "if [ $command = ls ]; then mv '\(source)' '\(source)-unplugged'; fi")
        #expect(missedPaths(try job.run()) == [image])
    }

    @Test func otherFilesThatChangeAreNotReported() throws {
        try setUp()
        try createImage("source/app.log")
        let log = scratch.path(of: "source/app.log")
        #expect(
            try job(after: "overwrite '\(log)' bbbb").run().lastAttempt?.outcome == complete)
        #expect(try scratch.calls(of: "backup") == 1)
    }

    /// Changing the permissions changes the ctime, as a download does.
    @Test(arguments: ["source/disk.dmg", "source/folder/disk.dmg"])
    func aDownloadDoesNotLookLikeAChange(path: String) throws {
        try setUp()
        try createImage(path)
        // Either the file is only in iCloud or, unknown to us, everything in its folder.
        let isInFolder = path.contains("folder")
        try scratch.setICloudOnly(isInFolder ? "source/folder" : path, true)
        let job = try job(after: "chmod 600 '\(scratch.path(of: path))'")
        #expect(try job.run().lastAttempt?.outcome == complete)
        #expect(try scratch.calls(of: "backup") == 1)
    }

    /// If it did change, its ctime tells the next backup to read it again.
    @Test func ifAFileCannotBeComparedTheBackupIsNotComplete() throws {
        let repository = try setUp()
        try createImage()
        let job = try job(script: "if [ $command = ls ]; then exit 1; fi")
        #expect(missedPaths(try job.run()) == [image])
        #expect(try !repository.snapshots().contains(where: \.isComplete))
    }

    // MARK: - A real encrypted disk image

    private func hdiutil(_ arguments: [String]) throws {
        // The password is only for this image. "-stdinpass" reads it from stdin.
        let result = try runForDestinationTest(
            "/bin/sh", ["-c", "printf secret | /usr/bin/hdiutil \"$@\"", "sh"] + arguments,
            in: scratch.url)
        guard result.code == 0 else { throw DestinationTestFailure(result.output) }
    }

    @Test func aRealEncryptedImageInUseIsNamedAndFineOnceItIsClosed() throws {
        let repository = try setUp()
        let image = scratch.path(of: "source/vault.dmg")
        try hdiutil([
            "create", "-size", "300m", "-fs", "HFS+", "-volname", "Vault", "-encryption", "AES-256",
            "-stdinpass", image,
        ])
        let mountPoint = scratch.path(of: "mounted")
        func attach(_ image: String) throws {
            try hdiutil([
                "attach", "-nobrowse", "-noautoopen", "-stdinpass", "-mountpoint", mountPoint,
                image,
            ])
        }
        func detach() throws { try hdiutil(["detach", "-force", mountPoint]) }
        try attach(image)
        defer { try? detach() }

        // Writes without a pause, so that it hits the reading.
        let isDone = Mutex(false)
        let writer = DispatchGroup()
        writer.enter()
        Thread.detachNewThread {
            defer { writer.leave() }
            let file = open(mountPoint + "/text", O_WRONLY | O_CREAT, 0o644)
            defer { close(file) }
            var number = 0
            while !isDone.withLock({ $0 }) {
                number += 1
                let text = String(repeating: "\(number) ", count: 10_000)
                _ = pwrite(file, text, text.utf8.count, 0)
                _ = fcntl(file, F_FULLFSYNC)
            }
        }
        let job = try job()
        let status = Result { try job.run() }
        isDone.withLock { $0 = true }
        writer.wait()
        #expect(missedPaths(try status.get()) == [image])

        try Data("the end".utf8).write(to: URL(filePath: mountPoint + "/last"))
        try detach()
        #expect(try job.run().lastAttempt?.outcome == complete)

        // The copy can be opened and has the last state.
        let id = try #require(try repository.snapshots().first(where: \.isComplete)).id
        let copy = scratch.path(of: "copy.dmg")
        #expect(
            try repository.restic.run(
                ["dump", "--target", copy, id, image], onLine: { _ in }
            ).code == 0)
        try attach(copy)
        #expect(
            try String(contentsOfFile: mountPoint + "/last", encoding: .utf8) == "the end")
    }
}
