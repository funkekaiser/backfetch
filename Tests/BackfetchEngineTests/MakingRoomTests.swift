import BackfetchCore
import BackfetchTestSupport
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

/// What happens when the backup disk is full, on small disk images that really fill up, and with a made-up
/// disk where the exact numbers matter.
extension BackupJobTests {
    private static let start = Date(timeIntervalSince1970: 4_102_444_800)
    private static let day = 24.0 * 3600

    private var full: Status.Outcome { .failed(reason: FullDisk.backupDisk.explanation) }

    /// A real disk with a repository.
    private func setUpOnDisk(fileSystem: String = "HFS+") throws -> TestDisk {
        let disk = try TestDisk(in: scratch.url, megabytes: 200, fileSystem: fileSystem)
        try disk.attach(at: scratch.url.appending(path: "repo"))
        try setUp()
        return disk
    }

    /// One old backup for each entry, weeks apart and long ago, with a file of its own of that many
    /// megabytes. Then one small backup on each of the last 30 days. Returns the times of the old ones.
    @discardableResult
    private func makeHistory(old: [Int], label: String = "complete") throws -> [Date] {
        var restic = scratch.restic()
        restic.environment = ["TZ": "UTC", "RESTIC_PACK_SIZE": "4"]
        let host = try ThisMac.id()
        func backUp(at time: Date) throws {
            let arguments = ResticArguments.backup(
                sources: [source], host: host, time: time, parent: .nothing,
                exclusions: ["--tag", label], ignoreCtime: false)
            #expect(try restic.run(arguments, onLine: { _ in }).code == 0)
        }
        let times = old.indices.map { Self.start - Double(400 - $0 * 14) * Self.day }
        for (megabytes, time) in zip(old, times) {
            try scratch.writeRandomFile("source/big", megabytes: megabytes)
            try backUp(at: time)
        }
        try? FileManager.default.removeItem(atPath: scratch.path(of: "source/big"))
        for day in 1...30 { try backUp(at: Self.start - Double(day) * Self.day) }
        return times
    }

    /// Makes a backup this many hours later. The next weekly tidy-up is far away.
    private func backUp(
        _ hour: Double, _ script: String = "", _ change: (inout BackupJob) -> Void = { _ in }
    ) throws -> Status {
        var job = job
        job.installation.restic = try scratch.wrappedRestic("export RESTIC_PACK_SIZE=4\n" + script)
        let time = Self.start + hour * 3600
        job.now = { time }
        if hour == 0 { try changeStatus { $0.planTidyUp(now: time, inDays: 7) } }
        change(&job)
        return try job.run()
    }

    private func times() throws -> [Date] {
        try Repository(restic: scratch.restic()).snapshots().map(\.time).sorted()
    }

    private func count(_ command: String) throws -> Int { try scratch.calls(of: command) }

    /// A disk with nothing on it but the repository. Without the space that a file system itself needs.
    private func madeUpDisk(size: Int64, otherFiles: Int64) -> @Sendable (String) -> FullDisk.Space?
    {
        let (scratch, repo) = (scratch, scratch.url.appending(path: "repo").lastPathComponent)
        return { path in
            guard path.hasSuffix("/" + repo) else { return Volumes.space(at: path) }
            let used = (try? scratch.dataFiles().values.reduce(0, +)) ?? 0
            return .init(free: max(0, size - otherFiles - Int64(used)), size: size)
        }
    }

    // MARK: - Real disks

    /// From the first stop to the backup that fits, on a real disk.
    @Test(arguments: ["HFS+", "APFS"])
    func aFullDiskGetsRoomUntilTheBackupFits(fileSystem: String) throws {
        let disk = try setUpOnDisk(fileSystem: fileSystem)
        let old = try makeHistory(old: Array(repeating: 8, count: 18))
        let recent = try times().filter { !old.contains($0) }
        #expect(recent.count == 30)

        try scratch.writeRandomFile("source/new", megabytes: 100)
        var outcomes: [Status.Outcome?] = []
        var left = old.count
        for hour in 0..<8 {
            let checks = try hour == 0 ? 0 : count("check")
            let status = try backUp(Double(hour))
            outcomes.append(status.lastAttempt?.outcome)
            let now = try times()
            // The oldest go first, and nothing else goes.
            let kept = old.filter(now.contains)
            #expect(kept == Array(old.suffix(kept.count)))
            #expect(recent.allSatisfy { now.contains($0) })
            #expect(status.tidyUpProblem == nil)
            if status.lastAttempt?.outcome.withoutDetails != full { break }
            #expect(try count("check") == checks + 1)
            left = kept.count
        }
        #expect(outcomes.count > 1 && outcomes.dropLast().allSatisfy { $0?.withoutDetails == full })
        #expect(outcomes.last == .complete(vanished: []))
        // 100 MB fit without the others.
        #expect(left > 0 && left < old.count)
        #expect(
            try Repository(restic: scratch.restic()).output(["check", "--read-data"]).exit.code == 0
        )
        withExtendedLifetime(disk) {}
    }

    /// Other files have taken the last byte, so restic cannot even write the lock that the clean-up needs. As soon as
    /// the user has done what the message says, all is well again.
    @Test func aDiskThatIsFullToTheLastByteIsExplained() throws {
        let disk = try setUpOnDisk()
        try makeHistory(old: [3, 3, 3])
        let before = try times()
        let other = scratch.path(of: "repo/other files")
        try fillDisk(with: other)
        try scratch.writeRandomFile("source/new", megabytes: 5)

        let status = try backUp(0)
        guard case .failed(let reason, let details) = status.lastAttempt?.outcome else {
            Issue.record("expected a failure")
            return
        }
        #expect(reason == FullDisk.backupDisk.cleanUpExplanation)
        #expect(details?.contains("no space left on device") == true)
        #expect(status.details == details)
        #expect(status.tidyUpProblem == reason && status.isTidyUpFailing)
        // Once, and without the words of restic.
        let words = status.summary(now: Self.start)
        #expect(words.ranges(of: "completely full").count == 1)
        #expect(!words.contains("no space left") && !words.contains("Backfetch makes room"))
        #expect(try times() == before)

        // Still too little for a backup, but enough to clean up at once and not only on the next day.
        let handle = try #require(FileHandle(forWritingAtPath: other))
        try handle.truncate(atOffset: handle.seekToEnd() - 1_500_000)
        try handle.close()
        let second = try backUp(1)
        #expect(second.lastAttempt?.outcome.withoutDetails == full)
        #expect(try count("check") == 2 && count("forget") > 0)

        try FileManager.default.removeItem(atPath: other)
        let third = try backUp(2)
        #expect(third.lastAttempt?.outcome == .complete(vanished: []))
        #expect(third.tidyUpProblem == nil)
        #expect(!third.needsAttention(now: Self.start + 3 * 3600))
        withExtendedLifetime(disk) {}
    }

    /// On APFS, macOS sometimes still has room for the lock then, and sometimes not. Both ways, the message fits.
    @Test func anAPFSDiskThatIsFullToTheLastByteIsExplainedToo() throws {
        let disk = try setUpOnDisk(fileSystem: "APFS")
        try makeHistory(old: [3, 3, 3])
        let recent = try times().suffix(30)
        let other = scratch.path(of: "repo/other files")
        try fillDisk(with: other)
        try scratch.writeRandomFile("source/new", megabytes: 5)

        let status = try backUp(0)
        guard case .failed(let reason, _) = status.lastAttempt?.outcome else {
            Issue.record("expected a failure, got \(status)")
            return
        }
        #expect(FullDisk.isAboutBackupDisk(reason), "\(reason)")
        #expect(!status.summary(now: Self.start).contains("no space left"))
        #expect(try times().suffix(30) == recent)

        try FileManager.default.removeItem(atPath: other)
        let second = try backUp(1)
        #expect(second.lastAttempt?.outcome == .complete(vanished: []))
        #expect(second.tidyUpProblem.map(FullDisk.isAboutBackupDisk) != true)
        // With the new one, those are 30 days.
        #expect(try Set(times()).isSuperset(of: recent.suffix(29)))
        withExtendedLifetime(disk) {}
    }

    /// The check found room, but not what comes after it. That is only tried again the next day, so as soon as the
    /// user has made space, nothing may still say that the disk is full.
    @Test(arguments: ["forget", "prune"])
    func aCleanUpThatRunsOutOfSpaceIsForgottenOnceThereIsSome(command: String) throws {
        try setUp()
        try makeHistory(old: [3, 3, 3])
        let locks = scratch.path(of: "repo/locks")
        let script = """
            if [ $command = \(command) ]; then
              echo 'Fatal: unable to create lock in backend: open \(locks)/1-tmp-2: no space left on device' >&2
              exit 1
            fi
            """
        let problem = FullDisk.backupDisk.unfinishedCleanUpExplanation
        for hour in [0.0, 1] {
            let status = try backUp(hour, script) {
                $0.diskSpace = self.madeUpDisk(size: 100_000_000, otherFiles: 90_000_000)
            }
            #expect(status.tidyUpProblem == problem)
            let words = status.summary(now: Self.start + hour * 3600)
            #expect(words.ranges(of: "The backup disk is").count == 1)
            #expect(!words.contains("makes room if it can") && !words.contains("The next try"))
        }
        #expect(try count("check") == 1)
        let status = try backUp(2) {
            $0.diskSpace = self.madeUpDisk(size: 100_000_000, otherFiles: 10_000_000)
        }
        #expect(status.lastAttempt?.outcome == .complete(vanished: []))
        #expect(status.tidyUpProblem == nil)
        #expect(!status.needsAttention(now: Self.start + 3 * 3600))
    }

    /// Then the disk is not full, whatever restic says about its files.
    @Test func aDiskThatIsPulledOutDuringTheCleanUpIsNamed() throws {
        let disk = try setUpOnDisk()
        try makeHistory(old: [3, 3, 3])
        let repo = scratch.path(of: "repo")
        let status = try backUp(
            200,
            """
            if [ $command = check ]; then
              hdiutil detach -quiet -force '\(repo)'
              echo 'Fatal: unable to create lock in backend: open \(repo)/locks/1-tmp-2: no such file or directory' >&2
              exit 1
            fi
            """
        ) {
            // The Mac itself, once the disk is gone.
            $0.diskSpace = { _ in .init(free: 500_000_000_000, size: 1_000_000_000_000) }
        }
        #expect(status.lastAttempt?.outcome == .complete(vanished: []))
        #expect(status.tidyUpProblem?.contains("was disconnected") == true)
        withExtendedLifetime(disk) {}
    }

    /// The same reason can mean the disk of this Mac.
    @Test func ifTheMacIsFullTheCleanUpSaysSo() throws {
        try setUp()
        _ = try backUp(0)
        let script = """
            if [ $command = check ]; then
              echo 'Fatal: write /tmp/restic-check-cache: no space left on device' >&2; exit 1
            fi
            """
        let status = try backUp(200, script) {
            $0.temporaryFolder = FileManager.default.temporaryDirectory
            $0.diskSpace = { path in
                path.hasSuffix("/repo")
                    ? Volumes.space(at: path) : .init(free: 1_000, size: 100_000_000_000)
            }
        }
        #expect(status.lastAttempt?.outcome == .complete(vanished: []))
        #expect(status.tidyUpProblem == FullDisk.mac.explanation)
    }

    /// Slowly, because the space is measured once a second. After the stop, restic first finishes the files that it is
    /// just writing. Over one connection that is a single file, which takes 5 of the 45 seconds until restic is killed.
    @Test func theBackupStopsBeforeTheDiskIsFull() throws {
        let disk = try setUpOnDisk()
        // The margin is 4 MB.
        #expect(try backUp(0).lastAttempt?.outcome == .complete(vanished: []))
        try scratch.writeRandomFile("repo/other files", megabytes: 180)
        try scratch.writeRandomFile("source/new", megabytes: 100)
        let log = scratch.path(of: "output")
        let status = try backUp(
            1,
            """
            if [ $command = backup ]; then
              exec '\(scratch.restic().executable.path)' -o local.connections=1 --limit-upload 1000 \\
                "$@" > '\(log)' 2>&1
            fi
            """)
        #expect(status.lastAttempt?.outcome.withoutDetails == full)
        let output = try String(contentsOfFile: log, encoding: .utf8)
        #expect(!output.contains("no space left"))
        // It ended by itself. A killed one leaves unfinished files that restic never removes.
        #expect(output.contains(#""code":130"#))
        // Only one backup, so nothing can be removed.
        #expect(status.tidyUpProblem == RepositoryError.tooLittleSpace.description)
        // What the stopped one had written is gone.
        #expect(try scratch.dataFiles().values.reduce(0, +) < 1_000_000)
        withExtendedLifetime(disk) {}
    }

    /// A clone of the files holds on to their space, as a snapshot of the disk does. Making one of those
    /// needs an administrator.
    @Test func ifTheSpaceDoesNotAppearNothingMoreIsRemovedForAWeek() throws {
        let disk = try setUpOnDisk(fileSystem: "APFS")
        let old = try makeHistory(old: Array(repeating: 8, count: 18))
        let clone = scratch.path(of: "repo/clone")
        #expect(clonefile(scratch.path(of: "repo/data"), clone, 0) == 0)
        // Less to fill, slowly, for the first backup.
        let free = try #require(Volumes.space(at: scratch.path(of: "repo"))).free
        try scratch.writeRandomFile("repo/other files", megabytes: Int(free / 1_000_000) - 60)
        try scratch.writeRandomFile("source/new", megabytes: 100)
        // Slowly, as above: the disk must not be full to the last byte before the backup is stopped, because the
        // clean-up then cannot even begin.
        let slowly = """
            if [ $command = backup ]; then
              exec '\(scratch.restic().executable.path)' -o local.connections=1 --limit-upload 1000 "$@"
            fi
            """
        let first = try backUp(0, slowly)
        #expect(first.lastAttempt?.outcome.withoutDetails == full)
        #expect(first.tidyUpProblem == RepositoryError.spaceDidNotAppear.description)
        let left = try times()
        #expect(left.count < old.count + 30)
        let checks = try count("check")
        // Made up, because filling it again each time would take minutes.
        let stillFull = FullDisk.Space(free: 1_000_000, size: 200_000_000)
        for hour: Double in [1, 25, 144] {
            let outcome = try backUp(hour) { $0.diskSpace = { _ in stillFull } }.lastAttempt?
                .outcome
            #expect(outcome?.withoutDetails == full, "\(String(describing: outcome))")
            #expect(try times() == left)
        }
        #expect(try count("check") == checks)
        // At the weekly turn, the space is back.
        try FileManager.default.removeItem(atPath: clone)
        _ = try backUp(168)
        #expect(try count("check") == checks + 1)
        withExtendedLifetime(disk) {}
    }

    /// If something holds on to the space, it would otherwise remove more for nothing every hour.
    @Test func aCleanUpThatIsCutShortWaitsForADay() throws {
        try setUp()
        try makeHistory(old: Array(repeating: 3, count: 8))
        // Always the same, whatever is removed.
        let full = FullDisk.Space(free: 1_000_000, size: 100_000_000)
        // Every second prune is the one after the removal for space.
        let script = """
            if [ $command = prune ]; then
              [ $(($(grep -c '^prune' '\(scratch.path(of: "calls"))') % 2)) = 1 ] || exit 11
            fi
            """
        let first = try backUp(0, script) { $0.diskSpace = { _ in full } }
        #expect(first.tidyUpProblem == RepositoryError.restic(.locked, reason: nil).description)
        let left = try times()
        #expect(left.count < 38)
        for hour in [1.0, 2, 23] {
            _ = try backUp(hour, script) { $0.diskSpace = { _ in full } }
            #expect(try times() == left)
        }
        #expect(try count("check") == 1)
        _ = try backUp(24, script) { $0.diskSpace = { _ in full } }
        #expect(try count("check") == 2)
    }

    // MARK: - How many are removed

    /// The second one shares its file with a recent backup, so removing it gains nothing.
    @Test(arguments: [(1, 1), (5, 3), (8, 4), (11, 5)])
    func noMoreAreRemovedThanNeeded(megabytes: Int64, count: Int) throws {
        let repository = try setUp()
        let old = try makeHistory(old: [3, 1, 3, 3, 3, 3])
        // Put the file of the second one into a recent backup.
        let all = try repository.snapshots()
        let shared = try #require(all.first { $0.time == old[1] })
        let target = scratch.path(of: "restored")
        #expect(
            try repository.restic.run(
                ["restore", shared.id, "--target", target], onLine: { _ in }
            ).code == 0)
        try FileManager.default.copyItem(
            atPath: target + source + "/big", toPath: source + "/shared")
        #expect(try backUp(0).lastAttempt?.outcome == .complete(vanished: []))

        let free = { [scratch] () -> Int64? in
            (try? scratch.dataFiles().values.reduce(0, +)).map { 1_000_000_000 - Int64($0) }
        }
        let before = try #require(free())
        let newest = Self.start
        try repository.tidyUp(
            newest: newest, freeSpace: free,
            missing: { try before + megabytes * 1_000_000 - #require(free()) },
            onCleanCheck: {})
        #expect(try times().prefix(6 - count) == old.suffix(6 - count))
        // All of the last 30 days that have one.
        #expect(try times().filter { $0 > Self.start - 29.5 * Self.day }.count == 30)
        let after = try #require(free())
        #expect(after >= before + megabytes * 1_000_000)
        #expect(try repository.output(["check", "--read-data"]).exit.code == 0)
    }

    @Test func theEstimateIsWhatIsReallyFreed() throws {
        let repository = try setUp()
        let old = try makeHistory(old: [3, 1, 2, 3])
        let all = try repository.snapshots()
        try repository.prune(isSpaceShort: true)
        func used() throws -> Int64 { Int64(try scratch.dataFiles().values.reduce(0, +)) }
        let before = try used()
        let going = all.filter { old.prefix(3).contains($0.time) }
        let estimate =
            try repository.size(of: all) - repository.size(of: all.filter { !going.contains($0) })
        #expect(
            try repository.restic.run(["forget", "--"] + going.map(\.id), onLine: { _ in }).code
                == 0)
        try repository.prune(isSpaceShort: true)
        let freed = before - (try used())
        #expect(estimate > 6_000_000 && abs(freed - estimate) < 20_000)
        #expect(try repository.size(of: []) == 0)
    }

    // MARK: - When none is removed

    @Test func ifAllTogetherAreNotEnoughAllStay() throws {
        try setUp()
        try makeHistory(old: [3, 3, 3])
        let before = try times()
        // 2% are 20 MB, and the backups that may go free only 9.
        let disk = madeUpDisk(size: 1_000_000_000, otherFiles: 985_000_000)
        let status = try backUp(0) { $0.diskSpace = disk }
        #expect(status.lastAttempt?.outcome.withoutDetails == full)
        #expect(status.tidyUpProblem == RepositoryError.tooLittleSpace.description)
        #expect(try times() == before)
        #expect(try count("backup") == 0 && count("check") == 1)

        // Once a day is enough, because it takes long and changes nothing.
        for hour in [1.0, 23.9] { _ = try backUp(hour) { $0.diskSpace = disk } }
        #expect(try count("check") == 1)
        _ = try backUp(24) { $0.diskSpace = disk }
        #expect(try count("check") == 2 && times() == before)

        // Somebody has deleted other files.
        let fixed = try backUp(48) {
            $0.diskSpace = self.madeUpDisk(size: 1_000_000_000, otherFiles: 0)
        }
        #expect(fixed.lastAttempt?.outcome == .complete(vanished: []))
        #expect(fixed.tidyUpProblem == nil)
    }

    /// What the failed ones have written must not fill the disk until the clean-up of the next day.
    @Test func onceTheFilesFitAgainTheNextBackupWorks() throws {
        let disk = try setUpOnDisk()
        #expect(try backUp(0).lastAttempt?.outcome == .complete(vanished: []))
        let before = Set(try scratch.dataFiles().keys)
        try scratch.writeRandomFile("source/new", megabytes: 300)
        for hour in [1.0, 2, 3] {
            let status = try backUp(hour)
            #expect(status.lastAttempt?.outcome.withoutDetails == full)
            #expect(status.tidyUpProblem == RepositoryError.tooLittleSpace.description)
            #expect(try Set(scratch.dataFiles().keys) == before)
        }
        #expect(try count("check") == 1 && count("backup") == 4)
        try FileManager.default.removeItem(atPath: scratch.path(of: "source/new"))
        let status = try backUp(4)
        #expect(status.lastAttempt?.outcome == .complete(vanished: []))
        // The warning goes too, and not only with the next clean-up.
        #expect(!status.needsAttention(now: Self.start + 5 * 3600))
        #expect(try count("check") == 1)
        withExtendedLifetime(disk) {}
    }

    // MARK: - When the next try is

    /// As the job, which is started every hour. Returns when it has made a backup, and the last status.
    private func runHourly(
        _ hours: ClosedRange<Int>, _ script: String = "",
        _ change: (inout BackupJob) -> Void = { _ in }
    ) throws -> (tries: [Int], last: Status?) {
        var tries: [Int] = []
        for hour in hours {
            let time = Self.start + Double(hour) * 3600
            let status = try store.read(Status.self, from: FileName.status)
            guard Schedule.isDue(now: time, status: status) else { continue }
            tries.append(hour)
            _ = try backUp(Double(hour), script, change)
        }
        return (tries, try store.read(Status.self, from: FileName.status))
    }

    /// The clean-up is part of each try. It comes at most one wait later than planned.
    @Test func aFullDiskIsTriedLessOftenAndTheCleanUpStillComesDaily() throws {
        let disk = try setUpOnDisk()
        #expect(try backUp(0).lastAttempt?.outcome == .complete(vanished: []))
        try scratch.writeRandomFile("source/new", megabytes: 300)
        let (tries, last) = try runHourly(1...29)
        #expect(tries == [1, 2, 4, 8, 12, 16, 20, 24, 28])
        #expect(try count("check") == 2)
        #expect(last?.lastAttempt?.outcome.withoutDetails == full && last?.tidyUpProblem != nil)
        withExtendedLifetime(disk) {}
    }

    /// The first failure does not delay the try for which the clean-up has made room.
    @Test func onceTheCleanUpHasMadeRoomTheNextTryFits() throws {
        let disk = try setUpOnDisk()
        try makeHistory(old: Array(repeating: 8, count: 18))
        try changeStatus { $0.planTidyUp(now: Self.start, inDays: 7) }
        try scratch.writeRandomFile("source/new", megabytes: 100)
        #expect(try runHourly(1...1).last?.lastAttempt?.outcome.withoutDetails == full)
        let (tries, last) = try runHourly(2...4)
        #expect(tries == [2, 3, 4])
        #expect(last?.lastAttempt?.outcome == .complete(vanished: []))
        withExtendedLifetime(disk) {}
    }

    /// There was no check right before, so restic itself has to notice it.
    @Test func whatFailedBackupsLeftStaysIfSomethingIsMissing() throws {
        let repository = try setUp()
        try makeHistory(old: [3, 3])
        try changeStatus { $0.planTidyUp(now: Self.start, problem: "no", inDays: 1) }
        let largest = try #require(try scratch.dataFiles().max { $0.value < $1.value }).key
        try FileManager.default.removeItem(atPath: scratch.path(of: "repo/data/" + largest))
        try scratch.write("left over", to: "repo/data/00/" + String(repeating: "0", count: 64))
        let before = Set(try scratch.dataFiles().keys)
        let status = try backUp(1) {
            $0.diskSpace = self.madeUpDisk(size: 100_000_000, otherFiles: 99_000_000)
        }
        #expect(status.lastAttempt?.outcome.withoutDetails == full)
        #expect(try count("prune") == 1 && count("check") == 0)
        #expect(try Set(scratch.dataFiles().keys) == before)
        #expect(try repository.snapshots().count == 32)
    }

    @Test func aDiskThatIsTooFullAtTheStartGetsRoomToo() throws {
        try setUp()
        let old = try makeHistory(old: [3, 3, 3])
        let disk = madeUpDisk(size: 100_000_000, otherFiles: 90_000_000)
        #expect(try backUp(0) { $0.diskSpace = disk }.lastAttempt?.outcome.withoutDetails == full)
        #expect(try count("backup") == 0)
        #expect(try times().prefix(1) == old.suffix(1))
        #expect(
            try backUp(1) { $0.diskSpace = disk }.lastAttempt?.outcome == .complete(vanished: []))
    }

    @Test func beforeTheFirstCompleteBackupNoneIsRemovedForSpace() throws {
        try setUp()
        try makeHistory(old: [3, 3, 3], label: "incomplete")
        let before = try times()
        let status = try backUp(0) {
            $0.diskSpace = self.madeUpDisk(size: 100_000_000, otherFiles: 90_000_000)
        }
        #expect(status.lastAttempt?.outcome.withoutDetails == full)
        #expect(status.tidyUpProblem == RepositoryError.noCompleteBackup.description)
        // Or the warning would stay after there is enough.
        #expect(status.isTidyUpShortOfSpace)
        #expect(try times() == before)
    }

    @Test func aFullDiskIsNoReasonToRemoveAnythingWithoutACleanCheck() throws {
        try setUp()
        try makeHistory(old: [3, 3, 3])
        let before = try times()
        let disk = madeUpDisk(size: 100_000_000, otherFiles: 90_000_000)
        let damage = "if [ $command = check ]; then \(Scratch.reportDamage); fi"
        for hour in [0.0, 1, 2] {
            let status = try backUp(hour, damage) { $0.diskSpace = disk }
            #expect(status.damage != nil && status.lastAttempt?.outcome.withoutDetails == full)
        }
        #expect(try count("check") == 1 && times() == before)
        #expect(try count("forget") == 0 && count("prune") == 0)
    }

    /// Without the size of what stays, nobody knows what is enough.
    @Test func ifTheEstimateFailsNoneIsRemovedForSpace() throws {
        try setUp()
        try makeHistory(old: [3, 3, 3])
        let before = try times()
        let status = try backUp(0, "if [ $command = stats ]; then echo '{}'; exit 0; fi") {
            $0.diskSpace = self.madeUpDisk(size: 100_000_000, otherFiles: 90_000_000)
        }
        #expect(status.tidyUpProblem?.contains("unexpected answer") == true)
        #expect(!status.isTidyUpDue(now: Self.start + 3600, isSpaceShort: true))
        #expect(try times() == before)
    }

    @Test func aDiskThatCannotBeMeasuredIsNotFull() throws {
        try setUp()
        let status = try backUp(0) { $0.diskSpace = { _ in nil } }
        #expect(status.lastAttempt?.outcome == .complete(vanished: []))
    }

    /// restic's text alone is not reliable: on a full disk, it can be this one.
    @Test func aFullDiskIsNoticedWhateverResticSays() throws {
        try setUp()
        try makeHistory(old: [3, 3, 3])
        let isFull = Mutex(false)
        let marker = scratch.path(of: "seen")
        let status = try backUp(
            0,
            """
            if [ $command = backup ]; then
              touch '\(marker)'
              echo 'Fatal: unable to save snapshot: open /x-tmp-1: no such file or directory' >&2; exit 1
            fi
            """
        ) {
            $0.diskSpace = { path in
                if FileManager.default.fileExists(atPath: marker) { isFull.withLock { $0 = true } }
                return .init(
                    free: isFull.withLock { $0 } ? 10_000_000 : 900_000_000_000,
                    size: 1_000_000_000_000)
            }
        }
        #expect(status.lastAttempt?.outcome.withoutDetails == full)
        #expect(status.tidyUpProblem == RepositoryError.tooLittleSpace.description)
    }

    /// Above the margin, only the words of restic say that the disk is full, wherever they are. That makes room.
    @Test func whatResticSaysAboutSpaceMakesRoom() throws {
        try setUp()
        let old = try makeHistory(old: [3, 3, 3])
        let error =
            #"Fatal: unable to save snapshot\nwrite /repo/data/a0/a01b: no space left on device"#
        let script = """
            if [ $command = backup ]; then
              echo 'subprocess ssh: Authorized users only' >&2
              printf '%s\n' '{"message_type":"exit_error","code":1,"message":"\(error)"}' >&2
              exit 1
            fi
            """
        // 2 MB have to stay free, and 3 MB are.
        let used = Int64(try scratch.dataFiles().values.reduce(0, +))
        let disk = madeUpDisk(size: 100_000_000, otherFiles: 97_000_000 - used)
        let status = try backUp(0, script) { $0.diskSpace = disk }
        #expect(status.lastAttempt?.outcome.withoutDetails == full)
        #expect(try count("check") == 1 && count("forget") > 0)
        #expect(try times().prefix(1) == old.suffix(2).prefix(1))
    }

    // MARK: - Size limit

    /// Going over the limit once is fine.
    @Test func overTheLimitTheOldestGoAndTheBackupIsComplete() throws {
        try setUp()
        try expectTheLimitIsKept(destination: configuration().destination)
    }

    @Test(.enabled(if: Rclone.path != nil, Rclone.missing))
    func aServerWithALimitIsKeptBelowItToo() throws {
        try setUp()
        // The same repository, seen as a bucket.
        let (server, port) = try Rclone.serve(
            "s3", ["--auth-key", "test-id,test-secret", "."], in: scratch.url)
        let login = secrets.entries(of: id)
        try login.add("test-id", for: SecretName.s3KeyID)
        try login.add("test-secret", for: SecretName.s3Secret)
        try expectTheLimitIsKept(
            destination: .s3(
                try .init(
                    endpoint: "http://127.0.0.1:\(port)", bucket: "repo", prefix: nil,
                    region: "eu-central-1")))
        withExtendedLifetime(server) {}
    }

    private func expectTheLimitIsKept(destination: Destination) throws {
        let repository = Repository(restic: scratch.restic())
        let old = try makeHistory(old: [3, 3, 3, 3])
        var changed = try configuration()
        changed.destination = destination
        changed.sizeLimit = 13_000_000
        try save(changed)
        #expect(try backUp(0).lastAttempt?.outcome == .complete(vanished: []))
        #expect(try count("check") == 0 && times().prefix(4) == old[...])

        try scratch.writeRandomFile("source/new", megabytes: 3)
        let status = try backUp(1)
        #expect(status.lastAttempt?.outcome == .complete(vanished: []))
        #expect(status.tidyUpProblem == nil)
        // 15 MB, so one is enough.
        #expect(try times().prefix(3) == old.suffix(3))
        #expect(try times().count == 3 + 30 + 1)
        #expect(try repository.size(of: repository.snapshots()) < 13_000_000)
        #expect(try repository.output(["check", "--read-data"]).exit.code == 0)
        // Not every hour.
        let checks = try count("check")
        _ = try backUp(2)
        #expect(try count("check") == checks)
    }

    @Test func aLimitThatIsTooLowRemovesNothingAndSaysSo() throws {
        try setUp()
        let old = try makeHistory(old: [3, 3])
        try scratch.writeRandomFile("source/new", megabytes: 5)
        var changed = try configuration()
        changed.sizeLimit = 4_000_000
        try save(changed)
        for hour in [0.0, 1, 2] {
            let status = try backUp(hour)
            #expect(status.lastAttempt?.outcome == .complete(vanished: []))
            #expect(status.tidyUpProblem == RepositoryError.tooLittleSpace.description)
        }
        #expect(try times().prefix(2) == old[...] && count("check") == 1)

        // Still over a higher one, but now it is enough to remove the oldest.
        changed.sizeLimit = 9_000_000
        try save(changed)
        let status = try backUp(3)
        #expect(status.tidyUpProblem == nil)
        #expect(try times().first == old[1] && count("check") == 2)
    }

    /// Without another clean-up, because nothing has to go.
    @Test func aLimitThatIsHighEnoughEndsTheWarning() throws {
        try setUp()
        let old = try makeHistory(old: [3, 3])
        try scratch.writeRandomFile("source/new", megabytes: 5)
        var changed = try configuration()
        changed.sizeLimit = 4_000_000
        try save(changed)
        #expect(try backUp(0).needsAttention(now: Self.start))
        changed.sizeLimit = nil
        try save(changed)
        #expect(try !backUp(1).needsAttention(now: Self.start + 3600))
        #expect(try times().prefix(2) == old[...] && count("check") == 1)
    }
}
