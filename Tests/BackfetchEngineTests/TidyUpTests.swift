import BackfetchCore
import BackfetchTestSupport
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

/// What happens after the snapshot was made. In most of these tests, a script steps in for some of
/// restic's commands.
extension BackupJobTests {
    private func job(_ script: String) throws -> BackupJob {
        var job = job
        job.installation.restic = try scratch.wrappedRestic(script)
        return job
    }

    // MARK: - Damage

    @Test func afterDamageNothingIsRemovedUntilACheckIsClean() throws {
        let repository = try setUp()
        for hour in [0, 0.1, 0.2] { try backUp(hour: hour) }
        let (status, time) = try backUp(
            hour: 0.3, "if [ $command = check ]; then \(Scratch.reportDamage); fi", tidyUp: true)
        #expect(try scratch.calls(of: "check") == 1)
        #expect(try scratch.calls(of: "forget") == 0 && scratch.calls(of: "prune") == 0)
        #expect(try repository.snapshots().count == 4)
        #expect(status.damage == "pack bfdec03a: does not exist")
        #expect(status.nextTidyUp == time + 24 * 3600)

        let (next, _) = try backUp(hour: 0.4, tidyUp: true)
        #expect(next.damage == nil && next.lastAttempt?.outcome == complete)
        #expect(try repository.snapshots().count == 2)
    }

    @Test func aConnectionThatIsLostDuringTheCheckIsNotDamage() throws {
        try setUp()
        let repo = scratch.path(of: "repo")
        let status = try job(
            """
            if [ $command = check ]; then
              mv '\(repo)' '\(repo)-gone'
              \(Scratch.reportDamage)
            fi
            """
        ).run()
        #expect(status.damage == nil && status.tidyUpProblem != nil)
        #expect(status.isTidyUpDue(now: .now + 25 * 60 * 60))
        #expect(status.lastAttempt?.outcome == .complete(vanished: []))
    }

    @Test func damageTakesBackThatTheBackupWasComplete() throws {
        let repository = try setUp()
        let status = try job("if [ $command = check ]; then \(Scratch.reportDamage); fi").run()
        #expect(status.damage == "pack bfdec03a: does not exist")
        #expect(status.lastAttempt?.outcome == .incomplete(missed: []))
        #expect(status.lastComplete == nil && status.lastSnapshot != nil)
        #expect(try store.read(Status.self, from: FileName.status) == status)
        #expect(try logged().last == "Check ended with a problem. The backups are damaged.")
        // Nothing was missed, so the label is the same.
        #expect(try repository.snapshots().map(\.isComplete) == [true])
        #expect(status.isTidyUpDue(now: .now + 25 * 60 * 60))
        #expect(try scratch.calls(of: "forget") == 0 && scratch.calls(of: "prune") == 0)
    }

    @Test func onceTheDamageIsGoneTheBackupIsComplete() throws {
        let repository = try setUp()
        try changeStatus { $0.damage = "pack x does not exist" }
        let status = try job.run()
        #expect(status.damage == nil)
        #expect(status.lastAttempt?.outcome == .complete(vanished: []))
        #expect(try repository.snapshots().map(\.isComplete) == [true])
    }

    /// Then every backup fails, and the check that follows a backup would never come.
    @Test(arguments: ["config", "index"])
    func damageThatStopsEveryBackupIsConfirmed(place: String) throws {
        try setUp()
        try scratch.writeRandomFile("source/big", megabytes: 1)
        var job = try job("")
        let start = Date.now
        job.now = { start }
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
        let checks = try scratch.calls(of: "check")

        // One changed byte.
        let folder = scratch.path(of: "repo/" + place)
        let path =
            try place == "config"
            ? folder
            : folder + "/"
                + #require(try FileManager.default.contentsOfDirectory(atPath: folder).first)
        #expect(chmod(path, 0o600) == 0)
        let intact = try Data(contentsOf: URL(filePath: path))
        var data = intact
        data[data.count / 2] ^= 1
        try data.write(to: URL(filePath: path))
        // Otherwise restic would use its copy of the index.
        try FileManager.default.removeItem(atPath: scratch.path(of: "cache"))

        for (hour, count) in [(1, 1), (2, 1), (26, 2)] as [(Double, Int)] {
            job.now = { start + hour * 3600 }
            let status = try job.run()
            guard case .failed(let reason, _) = status.lastAttempt?.outcome else {
                Issue.record("expected a failure, got \(status)")
                return
            }
            #expect(reason == KnownCause.damagedData.words)
            #expect(status.damage != nil && status.lastComplete != nil)
            #expect(try scratch.calls(of: "check") == checks + count)
            let words = Situation.idle(status).words(now: start + hour * 3600)
            #expect(words.hasPrefix(Status.damageWarning) && !words.contains(Explanation.noHarm))
        }

        try intact.write(to: URL(filePath: path))
        job.now = { start + 52 * 3600 }
        let status = try job.run()
        #expect(status.damage == nil && status.lastAttempt?.outcome == .complete(vanished: []))
    }

    /// For example if a server returned it wrongly only once. The check says so, and does not come every hour.
    @Test func aSignOfDamageWithoutDamageIsCheckedOnceADay() throws {
        try setUp()
        _ = try job.run()
        let words = "Fatal: LoadRaw(<index/1b91b01e3f>): invalid data returned"
        var job = try job(
            """
            if [ $command = backup ]; then
              echo '{"message_type":"exit_error","code":1,"message":"\(words)"}' >&2; exit 1
            fi
            """)
        let start = Date.now
        for (hour, count) in [(1, 1), (2, 1), (26, 2)] as [(Double, Int)] {
            job.now = { start + hour * 3600 }
            let status = try job.run()
            #expect(
                status.lastAttempt?.outcome.withoutDetails
                    == .failed(reason: KnownCause.damagedData.words))
            #expect(status.damage == nil && status.tidyUpProblem == nil)
            #expect(try scratch.calls(of: "check") == count)
        }
        #expect(try scratch.calls(of: "prune") == 0)
    }

    /// The damage is gone, but the gap is not.
    @Test func aBackupWithAGapIsNotCompleteOnceTheDamageIsGone() throws {
        let repository = try setUp()
        try scratch.createICloudOnlyFile("source/large")
        #expect(truncate(scratch.path(of: "source/large"), 1000) == 0)
        try changeStatus { $0.damage = "pack x does not exist" }
        var job = job
        job.iCloud = .standIn
        job.freeSpace = { DownloadPlan.floor + 500 }
        let status = try job.run()
        #expect(status.damage == nil && status.lastComplete == nil)
        #expect(try repository.snapshots().map(\.isComplete) == [false])
    }

    /// Removing old backups can take hours, and a shutdown then must not hide the damage.
    @Test func whatTheCheckFoundIsSavedAtOnce() throws {
        try setUp()
        try changeStatus { $0.damage = "pack x does not exist" }
        let copy = scratch.path(of: "status during forget")
        _ = try job(
            "if [ $command = forget ]; then cp '\(store.folder.path)/status.json' '\(copy)'; fi"
        ).run()
        let saved = try #require(
            try JSONStore(folder: scratch.url).read(Status.self, from: "status during forget"))
        #expect(saved.damage == nil && saved.lastComplete != nil)
    }

    /// Each of them is downloaded once, and not again by every backup until the damage is gone.
    @Test func newICloudOnlyFilesAreReadOnlyOnceWhileThereIsDamage() throws {
        let repository = try setUp()
        _ = try job.run()
        try changeStatus { $0.damage = "pack x does not exist" }
        try scratch.createICloudOnlyFile("source/cloud.txt")

        let evicted = Mutex<[String]>([])
        var job = job
        job.iCloud = .standIn
        job.eviction = .standIn { url in evicted.withLock { $0.append(url.path) } }
        for _ in 1...2 {
            #expect(try job.run().lastAttempt?.outcome == .incomplete(missed: []))
        }
        // Only what restic has read is evicted.
        #expect(evicted.withLock { $0 } == [scratch.path(of: "source/cloud.txt")])
        #expect(try repository.snapshots().count == 3)
    }

    /// Without its cache, restic notices that the parent is damaged. What has not changed is not stored
    /// again, so the new snapshot is damaged as well, and only the older one is intact.
    ///
    /// - Parameter isReduced: whether the damage is found while the parent is reduced, or by the backup.
    @Test(arguments: [true, false])
    func aDamagedParentIsCheckedAtOnce(isReduced: Bool) throws {
        let repository = try setUp()
        try scratch.write("precious", to: "source/folder/precious.txt")
        _ = try job.run()
        let intact = try #require(try repository.snapshots().first).id
        let before = Set(try scratch.dataFiles().keys)
        try scratch.write("new", to: "source/folder/new.txt")
        usleep(2_100_000)
        _ = try job.run()
        for file in Set(try scratch.dataFiles().keys).subtracting(before) {
            let path = scratch.path(of: "repo/data/" + file)
            #expect(chmod(path, 0o600) == 0)
            try Data("junk".utf8).write(to: URL(filePath: path))
        }
        try FileManager.default.removeItem(atPath: scratch.path(of: "cache"))
        if isReduced { #expect(chmod(scratch.path(of: "source/one.txt"), 0o600) == 0) }

        let job = try job("")
        let status = try job.run()
        #expect(try scratch.calls(of: "rewrite") == (isReduced ? 1 : 0))
        #expect(status.damage != nil)
        guard case .incomplete = status.lastAttempt?.outcome else {
            Issue.record("expected incomplete, got \(status)")
            return
        }
        #expect(try scratch.calls(of: "forget") == 0 && scratch.calls(of: "prune") == 0)
        #expect(try repository.snapshots().contains { $0.id == intact })
    }

    /// A small disk with little space left is not the reason for everything that goes wrong.
    @Test func aParentThatCannotBeReducedStopsNoBackupOnASmallDisk() throws {
        try setUp()
        _ = try job.run()
        #expect(chmod(scratch.path(of: "source/one.txt"), 0o600) == 0)
        var job = try job(
            "if [ $command = rewrite ]; then echo 'Fatal: tree abc not found' >&2; exit 1; fi")
        job.diskSpace = { _ in .init(free: 450_000_000, size: 10_000_000_000) }
        let status = try job.run()
        #expect(status.lastAttempt?.outcome == complete)
        #expect(try scratch.calls(of: "rewrite") == 1 && scratch.calls(of: "check") == 1)
    }

    /// The script never ends by itself.
    @Test func aCheckThatRunsOutOfTimeIsNotClean() throws {
        try setUp()
        var restic = scratch.restic()
        restic.executable = try scratch.wrappedRestic(
            "if [ $command = check ]; then trap 'exit 130' INT; while :; do sleep 0.1; done; fi")
        var repository = Repository(restic: restic)
        repository.longCommandLimit = 1
        var wasClean = false
        #expect(throws: RepositoryError.noAnswer(reason: nil)) {
            try repository.tidyUp(newest: .now) { wasClean = true }
        }
        #expect(!wasClean)
        #expect(try scratch.calls(of: "forget") == 0 && scratch.calls(of: "prune") == 0)
    }

    // MARK: - Stopping and shutting down

    /// The script waits in the command until it is stopped. restic could then report anything, even
    /// damage.
    @Test(arguments: ["check", "forget", "prune"])
    func stoppingTheTidyUpIsNotAFailedBackup(command: String) throws {
        let repository = try setUp()
        let marker = scratch.path(of: "waiting")
        let status = try job(
            """
            if [ $command = \(command) ]; then
              stop() { \(Scratch.reportDamage); }
              trap stop INT
              touch '\(marker)'
              i=0; while [ $i -lt 300 ]; do sleep 0.1; i=$((i+1)); done
            fi
            """
        ).run(shouldStop: {
            FileManager.default.fileExists(atPath: marker) ? "You stopped it." : nil
        })
        #expect(FileManager.default.fileExists(atPath: marker))
        #expect(status.lastAttempt?.outcome == .complete(vanished: []))
        #expect(status.damage == nil)
        // It waits like after any other problem, but needs nobody's attention.
        #expect(status.tidyUpProblem != nil && !status.needsAttention(now: .now))
        #expect(!status.isTidyUpDue(now: .now, isSpaceShort: true))
        #expect(status.isTidyUpDue(now: .now + 24 * 3600))
        // Nothing else is started either.
        #expect(try scratch.calls(of: "prune") == (command == "prune" ? 1 : 0))
        #expect(try repository.snapshots().map(\.isComplete) == [true])
    }

    /// Otherwise nobody would hear of a check that never works.
    @Test func stoppingTheTidyUpHidesNoEarlierProblem() throws {
        try setUp()
        var limited = try configuration()
        limited.sizeLimit = 1_000_000_000
        try save(limited)
        try changeStatus { $0.planTidyUp(now: .now - 25 * 3600, problem: "no answer", inDays: 1) }
        let marker = scratch.path(of: "waiting")
        let status = try job(
            """
            if [ $command = check ]; then
              trap 'exit 130' INT; touch '\(marker)'; while :; do sleep 0.1; done
            fi
            """
        ).run(shouldStop: { FileManager.default.fileExists(atPath: marker) ? "stop" : nil })
        #expect(status.tidyUpProblem == "no answer" && status.needsAttention(now: .now))
        #expect(!status.isTidyUpDue(now: .now) && status.isTidyUpDue(now: .now + 25 * 3600))
        // Raising the limit still helps at once.
        #expect(status.isTidyUpDue(now: .now, sizeLimit: 1_000_000_001))
    }

    /// A shutdown every evening, for example. Until a check has ended, nobody knows about the damage.
    @Test func aCheckThatIsAlwaysStoppedDoesNotHideASignOfDamage() throws {
        let repository = try setUp()
        _ = try job.run()
        let id = try #require(try repository.snapshots().first).id
        let file = scratch.path(of: "repo/snapshots/\(id)")
        #expect(chmod(file, 0o600) == 0)
        try Data("junk".utf8).write(to: URL(filePath: file))
        let marker = scratch.path(of: "waiting")
        let job = try job(
            """
            if [ $command = check ]; then
              trap 'exit 130' INT; touch '\(marker)'; while :; do sleep 0.1; done
            fi
            """)
        for number in 1...2 {
            try? FileManager.default.removeItem(atPath: marker)
            let status = try job.run(shouldStop: {
                FileManager.default.fileExists(atPath: marker) ? "stop" : nil
            })
            // Not only a day later.
            #expect(try scratch.calls(of: "check") == number)
            #expect(status.isTidyUpDue(now: .now))
            #expect(status.needsAttention(now: .now) == (number == 2))
        }
    }

    @Test func aDiskThatIsPulledOutDuringTheTidyUpIsNamed() throws {
        let disk = try setUpOnSmallDisk()
        let mountPoint = scratch.path(of: "repo")
        let status = try job(
            "if [ $command = check ]; then hdiutil detach -quiet -force '\(mountPoint)'; fi"
        ).run()
        #expect(status.lastAttempt?.outcome == complete && status.damage == nil)
        #expect(status.tidyUpProblem?.contains("disk was disconnected") == true)
        #expect(
            try logged().last == "Check ended with a problem. The backup disk was disconnected.")
        withExtendedLifetime(disk) {}
    }

    /// With a real restore, which is slowed down.
    @Test func aRestoreThatIsRunningPutsOffTheTidyUp() throws {
        let repository = try setUp()
        try scratch.writeRandomFile("source/big", megabytes: 2)
        _ = try job.run()
        try makeTidyUpDue()
        let id = try #require(try repository.snapshots().first).id
        let restore = try scratch.startSlowRestic([
            "restore", id, "--target", scratch.path(of: "restored"),
        ])
        defer {
            restore.send(SIGKILL)
            _ = restore.waitForExit(seconds: 10)
        }
        let status = try job.run()
        #expect(!restore.waitForExit(seconds: 0))
        #expect(status.lastAttempt?.outcome == complete)
        // A check that could not finish is no damage, but the user is told.
        #expect(status.damage == nil && status.needsAttention(now: .now))
        #expect(
            status.tidyUpProblem == RepositoryError.restic(.locked, reason: nil).description)
        #expect(!status.isTidyUpDue(now: .now) && status.isTidyUpDue(now: .now + 25 * 3600))
    }

    /// Keeps a copy of our files as they are during the check, and goes on from there.
    @Test func aShutdownDuringTheTidyUpDoesNotLoseTheBackup() throws {
        try setUp()
        let folder = root.folder.path
        let copy = scratch.path(of: "during check")
        let calls = scratch.path(of: "calls")
        _ = try job(
            """
            if [ $command = check ]; then
              cp -R '\(folder)' '\(copy)'
              cp '\(calls)' '\(calls) before'
            fi
            """
        ).run()
        let before = try String(contentsOfFile: calls + " before", encoding: .utf8)
        #expect(before.contains("tag\n"))

        let interrupted = try JSONStore(folder: URL(filePath: copy))
        let copied = SavedSettings(root: interrupted)
        let saved = try #require(
            try copied.store(of: id).read(Status.self, from: FileName.status))
        #expect(saved.lastAttempt?.outcome == .complete(vanished: []))
        #expect(saved.lastComplete != nil && saved.isTidyUpDue(now: .now))

        var next = job
        next.installation.root = interrupted
        var changed = try configuration()
        changed.destination = .folder(try .init(volume: UUID(), path: "repo"))
        try copied.save(only: changed, id: id)
        let status = try next.run()
        #expect(status.lastAttempt?.outcome == .waitingForDisk)
        #expect(status.lastComplete == saved.lastComplete)
    }

    /// Whatever the reason, a check can take hours.
    @Test(arguments: ["check", "forget"])
    func aTidyUpThatNeverWorksIsNotRepeatedEachTime(command: String) throws {
        try setUp()
        let job = try job(
            "if [ $command = \(command) ]; then echo 'Fatal: not allowed' >&2; exit 1; fi")
        for _ in 1...3 {
            let status = try job.run()
            #expect(status.lastAttempt?.outcome == .complete(vanished: []))
            #expect(status.tidyUpProblem?.contains("does not know why") == true)
            #expect(status.details?.contains("not allowed") == true)
            #expect(status.isTidyUpDue(now: .now + 25 * 60 * 60))
        }
        #expect(try scratch.calls(of: "check") == 1)
        #expect(try scratch.calls(of: "prune") == 0)
    }

    // MARK: - Full disks

    @Test func aFullMacIsNotReportedAsAFullBackupDisk() throws {
        try setUp()
        let disk = try TestDisk(in: scratch.url)
        let temporary = scratch.url.appending(path: "temporary")
        try disk.attach(at: temporary)
        try scratch.writeRandomFile("source/big", megabytes: 100)
        var job = try job("")
        job.temporaryFolder = temporary
        #expect(
            try job.run().lastAttempt?.outcome.withoutDetails
                == .failed(reason: FullDisk.mac.explanation))
        #expect(try scratch.calls(of: "prune") == 0)
        withExtendedLifetime(disk) {}
    }

    /// Then not even the list of files for restic can be written.
    @Test func aCompletelyFullMacIsNamedToo() throws {
        try setUp()
        _ = try job.run()
        #expect(chmod(scratch.path(of: "source/one.txt"), 0o600) == 0)
        let disk = try TestDisk(in: scratch.url)
        let temporary = scratch.url.appending(path: "temporary")
        try disk.attach(at: temporary)
        let file = open(temporary.path + "/big", O_WRONLY | O_CREAT, 0o644)
        for size in [1_000_000, 1000, 1] {
            let bytes = [UInt8](repeating: 1, count: size)
            while write(file, bytes, size) == size {}
        }
        close(file)
        var job = try job("")
        job.temporaryFolder = temporary
        #expect(
            try job.run().lastAttempt?.outcome.withoutDetails
                == .failed(reason: FullDisk.mac.explanation))
        #expect(try scratch.calls(of: "backup") == 0)
        withExtendedLifetime(disk) {}
    }

    /// A server, for example, can say the same.
    @Test func ifNoDiskIsFullTheReasonIsRestics() throws {
        try setUp()
        let message = "Fatal: quota: no space left on device"
        var job = try job(
            """
            if [ $command = backup ]; then
              echo '{"message_type":"exit_error","code":1,"message":"\(message)"}' >&2; exit 1
            fi
            """)
        job.diskSpace = { _ in nil }
        let status = try job.run()
        guard case .failed(let reason, let details) = status.lastAttempt?.outcome else {
            Issue.record("expected a failure")
            return
        }
        #expect(reason == KnownCause.noSpace.words)
        #expect(details?.contains("quota: no space left on device") == true)
        #expect(try scratch.calls(of: "prune") == 0)
    }

    /// The case with damage also shows that there is something to clean up.
    @Test(arguments: [nil, "pack x does not exist"])
    func whatAFailedBackupLeftOnAFullDiskIsRemovedUnlessThereIsDamage(damage: String?) throws {
        let disk = try setUpOnSmallDisk()
        // In files of 4 MB, so that some of them are finished before the disk is full.
        let job = try job("export RESTIC_PACK_SIZE=4")
        _ = try job.run()
        try changeStatus { $0.damage = damage }
        let snapshots = try Repository(restic: scratch.restic()).snapshots()
        let before = Set(try scratch.dataFiles().keys)
        let checks = try scratch.calls(of: "check")

        try scratch.writeRandomFile("source/big", megabytes: 40)
        #expect(
            try job.run().lastAttempt?.outcome.withoutDetails
                == .failed(reason: FullDisk.backupDisk.explanation))
        let after = Set(try scratch.dataFiles().keys)
        if damage == nil {
            #expect(after == before)
        } else {
            #expect(after.isStrictSuperset(of: before))
        }
        #expect(try scratch.calls(of: "check") == checks + (damage == nil ? 1 : 0))
        #expect(try Repository(restic: scratch.restic()).snapshots() == snapshots)
        withExtendedLifetime(disk) {}
    }

    // MARK: - Removing old backups

    private var complete: Status.Outcome { .complete(vanished: []) }

    /// Makes a backup at this hour after a fixed date in the future. The files of the tests are older than
    /// that, as they should be.
    @discardableResult
    private func backUp(
        hour: Double, _ script: String = "", tidyUp: Bool = false
    ) throws -> (status: Status, time: Date) {
        let time = Date(timeIntervalSince1970: 4_102_444_800 + hour * 3600)
        var job = try job(script)
        job.now = { time }
        try changeStatus {
            $0.planTidyUp(now: tidyUp ? time - 8 * 24 * 3600 : time, inDays: 7)
        }
        return (try job.run(), time)
    }

    private func times(in repository: Repository) throws -> Set<Date> {
        Set(try repository.snapshots().map(\.time))
    }

    /// restic keeps the oldest one as well.
    @Test func oldBackupsAreRemovedAndTheirSpaceIsFreedOnlyOnceAWeek() throws {
        let repository = try setUp()
        let first = try backUp(hour: 0).time
        try scratch.writeRandomFile("source/big", megabytes: 10)
        let second = try backUp(hour: 0.2).time
        try FileManager.default.removeItem(atPath: scratch.path(of: "source/big"))
        let third = try backUp(hour: 0.4).time
        #expect(try times(in: repository) == [first, second, third])
        #expect(try scratch.calls(of: "check") == 0 && scratch.calls(of: "forget") == 0)

        let (status, last) = try backUp(hour: 0.6, tidyUp: true)
        #expect(status.lastAttempt?.outcome == complete && status.tidyUpProblem == nil)
        #expect(status.nextTidyUp == last + 7 * 24 * 3600)
        #expect(try times(in: repository) == [first, last])
        #expect(try scratch.dataFiles().values.reduce(0, +) < 1_000_000)
        #expect(try repository.output(["check", "--read-data"]).exit.code == 0)
    }

    /// The exact numbers, with a history that is made without Backfetch.
    @Test func whatIsPromisedIsKept() throws {
        let repository = try setUp()
        let start = Date(timeIntervalSince1970: 4_102_444_800)
        let host = try ThisMac.id()
        func makeBackups(_ tags: String, at times: [Date]) {
            DispatchQueue.concurrentPerform(iterations: times.count) { index in
                let arguments = ResticArguments.backup(
                    sources: [source], host: host, time: times[index], parent: .nothing,
                    exclusions: ["--tag", tags], ignoreCtime: false)
                var restic = repository.restic
                restic.environment["TZ"] = "UTC"
                let exit = try? restic.run(arguments, onLine: { _ in })
                #expect(exit?.code == 0)
            }
        }
        // Two in every hour of the last days, and before that two a day.
        let hours = (0..<60).flatMap {
            [start - Double($0) * 3600, start - Double($0) * 3600 - 60]
        }
        let days = (3..<100).flatMap { day in
            [0, 60].map { start - Double(day) * 24 * 3600 - Double($0) }
        }
        makeBackups("complete", at: hours + days)
        // One that missed something, long before the others of its kind.
        let gap = start - 50 * 24 * 3600 - 7200
        makeBackups("incomplete", at: [gap, start - 600])
        let unlabelled = start - 50 * 24 * 3600 - 3600
        makeBackups("backfetch", at: [unlabelled])

        try repository.tidyUp(newest: start) {}
        let all = try repository.snapshots()
        let left = all.filter { Set($0.tags) != ["backfetch"] }
        #expect(all.filter { Set($0.tags) == ["backfetch"] }.map(\.time) == [unlabelled])
        #expect(Set(left.filter { !$0.isComplete }.map(\.time)) == [gap, start - 600])
        let expected = Self.kept(of: hours + days)
        #expect(Set(left.filter(\.isComplete).map(\.time)) == expected)
        #expect(expected.count > 24 + 30)
    }

    /// Written again, more simply, instead of asking the code under test.
    static func kept(of times: [Date]) -> Set<Date> {
        // Its weeks begin on Monday, as for restic.
        var calendar = Calendar(identifier: .iso8601)
        calendar.timeZone = .gmt
        var kept = Set([times.min()].compactMap { $0 })
        let units: [(Set<Calendar.Component>, Int)] = [
            ([.year, .month, .day, .hour], 24), ([.year, .month, .day], 30),
            ([.yearForWeekOfYear, .weekOfYear], .max),
        ]
        for (unit, limit) in units {
            let last = Dictionary(grouping: times) { calendar.dateComponents(unit, from: $0) }
                .values.compactMap { $0.max() }
            kept.formUnion(last.sorted(by: >).prefix(limit))
        }
        return kept
    }

    /// For example because the connection was lost at that moment, or the Mac was switched off.
    @Test func aBackupWithoutItsLabelIsNeverRemoved() throws {
        let repository = try setUp()
        try backUp(hour: 0)
        for hour in [0.1, 0.2, 0.3] {
            let (status, time) = try backUp(hour: hour, "if [ $command = tag ]; then exit 1; fi")
            // It is only kept for longer. That is no reason to say that nothing is removed any more.
            #expect(status.lastAttempt?.outcome == complete && status.tidyUpProblem == nil)
            #expect(!status.isTidyUpDue(now: time + 24 * 3600))
        }
        try backUp(hour: 0.4)
        #expect(try backUp(hour: 0.5, tidyUp: true).status.tidyUpProblem == nil)
        let tags = try repository.snapshots().map(\.tags.count).sorted()
        #expect(tags == [1, 1, 1, 2, 2])
    }

    /// restic leaves one behind if it is killed while it removes the copy of a parent, and then refuses to
    /// list anything unless it is told not to lock. This stands in for that lock.
    @Test func aLeftoverLockDoesNotMakeAGoodBackupLookFailed() throws {
        try setUp()
        let lock = """
            case $command in snapshots|list|ls)
              case "$*" in *--no-lock*) ;; *) echo 'repository is already locked' >&2; exit 11 ;; esac
            esac
            """
        #expect(try backUp(hour: 0, lock).status.lastAttempt?.outcome == complete)
    }

    @Test func anIncompleteBackupNeverReplacesACompleteOne() throws {
        let repository = try setUp()
        let good = try [0, 0.1, 0.2].map { try backUp(hour: $0).time }
        #expect(chmod(scratch.path(of: "source/one.txt"), 0) == 0)
        let bad = try [0.3, 0.4].map { try backUp(hour: $0).time }
        let last = try backUp(hour: 0.5, tidyUp: true).time
        #expect(try times(in: repository) == [good[0], good[2], bad[0], last])
    }

    /// While the clock is wrong, dates do not say what is old.
    @Test func nothingIsRemovedIfAnotherBackupHasALaterDate() throws {
        let repository = try setUp()
        for hour in [0, 0.1, 0.2] { try backUp(hour: hour) }
        let future = try backUp(hour: 9000).time
        let (status, _) = try backUp(hour: 0.3, tidyUp: true)
        #expect(status.tidyUpProblem == RepositoryError.laterBackup(future).description)
        #expect(status.lastAttempt?.outcome == complete)
        #expect(try scratch.calls(of: "check") == 1)
        #expect(try repository.snapshots().count == 5)
        #expect(try scratch.calls(of: "forget") == 0 && scratch.calls(of: "prune") == 0)
    }

    /// The day alone would not do: both can be from the same one.
    @Test func theLaterBackupIsNamedWithItsTimeAndWhatToDo() {
        let text = RepositoryError.laterBackup(.now).description
        #expect(
            text.contains(/\d{4}-\d\d-\d\d \d\d:\d\d:\d\d, which is later than the current one/))
        #expect(text.contains("removed again after that date"))
    }

    /// `restic repair` keeps the labels, also of a backup in which it has emptied a file. So the guide has to
    /// remove them first.
    @Test func afterARepairNoOlderBackupIsReplacedOrCalledComplete() throws {
        let repository = try setUp()
        let restic = repository.restic
        func run(_ arguments: String...) throws {
            let lines = Lines()
            let code = try restic.run(arguments, onLine: lines.add).code
            #expect(code == 0, "\(lines.all)")
        }
        try scratch.write("version 1", to: "source/file.txt")
        let intact = try backUp(hour: 0).time
        let before = Set(try scratch.dataFiles().keys)
        try scratch.write("version 2, which gets lost", to: "source/file.txt")
        let emptied = try backUp(hour: 0.1).time
        let lost = Set(try scratch.dataFiles().keys).subtracting(before)
        try FileManager.default.removeItem(at: scratch.url.appending(path: "source/file.txt"))
        try backUp(hour: 0.2)
        // Only file contents. Without the list of a folder, the whole folder would be gone.
        let sizes = try scratch.dataFiles()
        let contents = try #require(lost.min { sizes[$0, default: 0] < sizes[$1, default: 0] })
        try FileManager.default.removeItem(atPath: scratch.path(of: "repo/data/" + contents))
        #expect(try backUp(hour: 0.3, tidyUp: true).status.damage != nil)

        try run("tag", "--tag", "backfetch", "--remove", "complete,incomplete")
        try run("repair", "index")
        try run("repair", "snapshots", "--forget")
        #expect(try repository.snapshots().allSatisfy { !$0.isComplete })

        let (status, _) = try backUp(hour: 0.4, tidyUp: true)
        #expect(status.damage == nil && status.lastAttempt?.outcome == complete)
        #expect(try times(in: repository).isSuperset(of: [intact, emptied]))
        #expect(try repository.snapshots().count == 5)
    }

    /// With real damage: the data is moved away and comes back.
    @Test func whileThereIsDamageNothingIsRemoved() throws {
        let repository = try setUp()
        for hour in [0, 0.1] { try backUp(hour: hour) }
        let away = scratch.path(of: "away")
        try FileManager.default.moveItem(atPath: scratch.path(of: "repo/data"), toPath: away)
        try FileManager.default.createDirectory(
            atPath: scratch.path(of: "repo/data"), withIntermediateDirectories: false)
        let (damaged, _) = try backUp(hour: 0.2, tidyUp: true)
        #expect(damaged.damage != nil && damaged.lastAttempt?.outcome == .incomplete(missed: []))
        // The next one only knows of it.
        let (known, time) = try backUp(hour: 0.3)
        #expect(known.lastAttempt?.outcome == .incomplete(missed: []))
        #expect(known.lastComplete != time)
        #expect(try repository.snapshots().count == 4)
        #expect(try scratch.calls(of: "forget") == 0 && scratch.calls(of: "prune") == 0)

        for folder in try FileManager.default.contentsOfDirectory(atPath: away) {
            let target = scratch.path(of: "repo/data/" + folder)
            try? FileManager.default.createDirectory(
                atPath: target, withIntermediateDirectories: false)
            for file in try FileManager.default.contentsOfDirectory(atPath: away + "/" + folder)
            where !FileManager.default.fileExists(atPath: target + "/" + file) {
                try FileManager.default.moveItem(
                    atPath: "\(away)/\(folder)/\(file)", toPath: "\(target)/\(file)")
            }
        }
        let (repaired, _) = try backUp(hour: 0.4, tidyUp: true)
        #expect(repaired.damage == nil && repaired.lastAttempt?.outcome == complete)
        #expect(try repository.snapshots().count == 2)
    }

    /// A second way to remove backups would not have the check and the comparison of dates in front of it.
    /// Whoever adds one has to change this test.
    @Test func onlyTheTidyUpCanRemoveBackups() throws {
        let sources = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources")
        var found: Set<String> = []
        for path in try FileManager.default.subpathsOfDirectory(atPath: sources.path)
        where path.hasSuffix(".swift") {
            let text = try String(contentsOf: sources.appending(path: path), encoding: .utf8)
            for line in text.split(separator: "\n")
            where line.contains(/"(forget|repair|--forget|--prune)"|forgetArguments/) {
                found.insert(line.trimmingCharacters(in: .whitespaces))
            }
        }
        #expect(
            found == [
                // Removes nothing but copies of a parent.
                #"if !ids.isEmpty { try run(["forget", "--"] + ids, shortCommandLimit) }"#,
                // In `Repository.tidyUp`.
                "try run(Retention.forgetArguments, longCommandLimit)",
                #"try run(["forget", "--"] + old.map(\.id), longCommandLimit)"#,
                "public static let forgetArguments = [",
                #""forget", "--tag", "\(tag),\(complete)", "--tag", "\(tag),\(incomplete)","#,
            ])
    }
}
