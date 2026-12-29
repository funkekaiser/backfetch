import BackfetchCore
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

/// Backups of the same files to three destinations. What happens to one must never matter for the others.
@Suite(.ownThreads)
struct SeveralDestinationsTests {
    private let test: BackupJobTests
    private var scratch: Scratch { test.scratch }
    private let ids = [UUID(), UUID(), UUID()]
    private let repositories: [Repository]

    init() throws {
        test = try BackupJobTests()
        var settings = BackupSettings(
            host: try ThisMac.id(), sources: [test.source], exclusions: [])
        var repositories: [Repository] = []
        for (index, id) in ids.enumerated() {
            let folder = test.scratch.url.appending(path: "repo \(index)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            var restic = test.scratch.restic()
            restic.repository = folder.path
            repositories.append(Repository(restic: restic))
            settings.add(
                SavedDestination(
                    id: id, destination: .folder(try Volumes.destination(for: folder)),
                    repositoryID: try repositories[index].create()))
        }
        self.repositories = repositories
        try test.saved.save(settings)
    }

    private func job(_ index: Int) -> BackupJob {
        var job = test.job
        job.id = ids[index]
        return job
    }

    private func store(_ index: Int) throws -> JSONStore {
        try test.saved.createStore(of: ids[index])
    }

    private func status(_ index: Int) throws -> Status? {
        try store(index).read(Status.self, from: FileName.status)
    }

    private func change(_ change: (inout BackupSettings) throws -> Void) throws {
        try test.saved.change(change)
    }

    /// Puts another destination into the entry, with the same ID.
    private func replace(_ index: Int, by destination: Destination) throws {
        try change { settings in
            var all = settings.destinations
            all[index].destination = destination
            for one in all { settings.remove(one.id) }
            for one in all { settings.add(one) }
        }
    }

    private let complete = Status.Outcome.complete(vanished: [])

    /// Restores the newest backup and compares it with the files on the Mac.
    private func expectNewestIsWhole(_ index: Int) throws {
        let repository = repositories[index]
        let newest = try #require(try repository.snapshots().max { $0.time < $1.time })
        #expect(newest.isComplete)
        let target = scratch.url.appending(path: "restored \(index)")
        #expect(try repository.restore([test.source], from: newest.id, into: target) == .complete)
        #expect(
            FileManager.default.contentsEqual(
                atPath: test.source, andPath: target.path + test.source))
        #expect(try repository.output(["check", "--read-data"]).exit.code == 0)
    }

    /// After sleep, all jobs start in the same moment. Only one works at a time, and each gets its turn.
    @Test func allAtOnceTakeTurnsAndAreWhole() async throws {
        try scratch.writeRandomFile("source/large", megabytes: 50)
        for number in 0..<300 { try scratch.write("\(number)", to: "source/many/\(number)") }
        // How many commands of restic run, for whatever repository. The end of a backup is noted too.
        let calls = scratch.path(of: "running")
        let restic = try scratch.fakeRestic(
            """
            repository=$2
            echo "begin $repository" >>'\(calls)'
            '\(scratch.restic().executable.path)' "$@"
            code=$?
            echo "end $repository" >>'\(calls)'
            exit $code
            """
        ).executable
        for round in 1...2 {
            try? FileManager.default.removeItem(atPath: calls)
            try scratch.write("round \(round)", to: "source/one.txt")
            let begin = Date.now
            let results = try await withThrowingTaskGroup(of: Status.self) { group in
                for index in ids.indices {
                    var job = job(index)
                    job.restic = restic
                    group.addTask { [job] in try await onOwnThread { _ in try job.run() } }
                }
                return try await group.reduce(into: []) { $0.append($1) }
            }
            let attempts = results.compactMap(\.lastAttempt).sorted { $0.start < $1.start }
            #expect(attempts.map(\.outcome) == [complete, complete, complete])
            for (one, next) in zip(attempts, attempts.dropFirst()) {
                #expect(next.start >= one.end)
            }
            // Nobody counts the wait as a part of the backup, but the schedule knows about it.
            #expect(attempts.allSatisfy { $0.asked ?? .distantPast >= begin })
            #expect(attempts.allSatisfy { $0.asked ?? .distantFuture <= attempts[0].end })

            // From the first to the last command of a backup, no other one has any.
            let lines = try String(contentsOfFile: calls, encoding: .utf8).split(separator: "\n")
            let order = lines.map { $0.split(separator: " ", maxSplits: 1)[1] }
            var turns: [Substring] = []
            for repository in order where turns.last != repository { turns.append(repository) }
            #expect(turns.count == 3 && Set(turns).count == 3)
        }
        for index in ids.indices { try expectNewestIsWhole(index) }
    }

    /// Whoever has just had its turn is not due, so it does not even wait while the others have theirs.
    @Test func whoeverHasHadItsTurnLetsTheOthersGoFirst() throws {
        for index in ids.indices {
            #expect(Schedule.isDue(now: .now, status: try status(index)))
            #expect(try job(index).run().lastAttempt?.outcome == complete)
            #expect(!Schedule.isDue(now: .now, status: try status(index)))
        }
    }

    // MARK: - Waiting

    /// Runs `body` while another backup has its turn, and one to the first destination waits for that. Returns what came
    /// of the one that waited.
    private func whileWaiting(
        for length: TimeInterval = 0, _ body: @escaping @Sendable () async throws -> Void,
        shouldStop: @escaping @Sendable () -> String? = { nil }
    ) async throws -> Status {
        let waits = Mutex(false)
        let job = job(0)
        let (root, release) = (test.root, DispatchSemaphore(value: 0))
        let hasTurn = DispatchSemaphore(value: 0)
        async let other: Void? = onOwnThread { _ in
            try BackupLock.inTurn(in: root, onWait: {}, shouldStop: { nil }) {
                hasTurn.signal()
                release.wait()
            }
        }
        _ = try await onOwnThread { _ in hasTurn.wait() }
        async let waiting = onOwnThread { _ in
            try job.run(
                onProgress: { if $0.phase == .waiting { waits.withLock { $0 = true } } },
                shouldStop: shouldStop)
        }
        while !waits.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(20)) }
        do {
            try await body()
        } catch {
            release.signal()
            throw error
        }
        release.signal()
        _ = try await other
        return try await waiting
    }

    @Test func aWaitingBackupSaysSoAndStartsOnlyAfterIt() async throws {
        let store = try store(0)
        let end = Mutex(Date.distantFuture)
        let status = try await whileWaiting({
            #expect(try BackupLock.isHeld(in: store))
            #expect(
                try store.read(BackupProgress.self, from: FileName.progress)
                    == BackupProgress(phase: .waiting))
            // Nothing has been tried yet.
            #expect(try store.read(Status.self, from: FileName.status) == nil)
            try await Task.sleep(for: .seconds(1))
            end.withLock { $0 = .now }
        })
        let attempt = try #require(status.lastAttempt)
        #expect(attempt.outcome == complete && attempt.start >= end.withLock { $0 })
        #expect(try #require(attempt.asked) < attempt.start - 1)
        #expect(status.lastComplete == attempt.start)
        #expect(try store.read(BackupProgress.self, from: FileName.progress) == nil)
    }

    @Test func aStopWhileWaitingIsNoFailedTry() async throws {
        let before = try job(0).run()
        let stop = Mutex(false)
        let isOver = Mutex(false)
        let store = try store(0)
        let status = try await whileWaiting(
            {
                stop.withLock { $0 = true }
                // It ends while the other backup still runs.
                while try BackupLock.isHeld(in: store) {
                    try await Task.sleep(for: .milliseconds(20))
                }
                isOver.withLock { $0 = true }
            }, shouldStop: { stop.withLock { $0 } ? "You stopped it." : nil })
        #expect(isOver.withLock { $0 } && status == before)
        #expect(try self.status(0) == before)
        #expect(try repositories[0].snapshots().count == 1)
        #expect(try store.read(BackupProgress.self, from: FileName.progress) == nil)
    }

    /// The wait can take days, and the user can change everything meanwhile.
    @Test func afterTheWaitTheSettingsCountAsTheyAreThen() async throws {
        try scratch.write("x", to: "source/movies/a")
        let saved = test.saved
        let exclusion = try #require(Exclusion(rawValue: test.source + "/movies"))
        _ = try await whileWaiting({ try saved.change { $0.exclusions = [exclusion] } })
        let id = try #require(try repositories[0].snapshots().first).id
        #expect(try repositories[0].files(in: id, folder: test.source).map(\.path).count == 1)

        await #expect(throws: TurnedOff.self) {
            _ = try await whileWaiting({ try saved.change { $0.isTurnedOff = true } })
        }
        try saved.change { $0.isTurnedOff = nil }
        let gone = ids[0]
        await #expect(throws: UnknownDestination()) {
            _ = try await whileWaiting({ try saved.change { $0.remove(gone) } })
        }
        #expect(try repositories[0].snapshots().count == 1)
    }

    @Test func aDiskThatIsAwayDoesNotQueue() async throws {
        try replace(1, by: .folder(try .init(volume: UUID(), path: "repo")))
        let unplugged = job(1)
        _ = try await whileWaiting({
            let status = try await onOwnThread { _ in
                try unplugged.run(onProgress: { _ in Issue.record("It has nothing to do.") })
            }
            #expect(status.lastAttempt?.outcome == .waitingForDisk)
        })
        #expect(try job(2).run().lastAttempt?.outcome == complete)
    }

    /// Its server does not answer, for example. When it is stopped, those that wait for it go on.
    @Test func oneThatHangsHoldsTheOthersUpUntilItIsStopped() async throws {
        let marker = scratch.path(of: "hangs")
        var hanging = job(0)
        hanging.restic = try scratch.wrappedRestic(
            """
            if [ $command = backup ]; then
              trap 'exit 130' INT
              touch '\(marker)'
              while :; do sleep 0.1; done
            fi
            """)
        let stop = Mutex(false)
        async let first = onOwnThread { [hanging] _ in
            try hanging.run(shouldStop: { stop.withLock { $0 } ? "You stopped it." : nil })
        }
        while !FileManager.default.fileExists(atPath: marker) {
            try await Task.sleep(for: .milliseconds(20))
        }
        let phases = Mutex<[BackupProgress.Phase]>([])
        async let second = onOwnThread { [job = job(1)] _ in
            try job.run(onProgress: { progress in phases.withLock { $0.append(progress.phase) } })
        }
        while phases.withLock({ $0.isEmpty }) { try await Task.sleep(for: .milliseconds(20)) }
        try await Task.sleep(for: .seconds(1))
        #expect(phases.withLock { $0 } == [.waiting])
        stop.withLock { $0 = true }
        #expect(try await first.lastAttempt?.outcome == .failed(reason: "You stopped it."))
        #expect(try await second.lastAttempt?.outcome == complete)
        #expect(phases.withLock { $0 }.prefix(2) == [.waiting, .preparing])
    }

    /// The jobs that have said that they wait. A class, because Swift 6.3 does not let several tasks use a local mutex.
    private final class Waiting: Sendable {
        let jobs = Mutex(Set<Int>())
    }

    /// Not in the order in which they came, and not by chance.
    @Test(arguments: [[0, 1, 2], [2, 1, 0], [1, 2, 0]])
    func whoeverHasGoneLongestWithoutATryGoesFirst(order: [Int]) async throws {
        // The first one never had a turn. The second has failed since its last complete backup, which is the newest.
        for (index, attempts) in [
            (order[1], [(5.0, complete), (4, .failed(reason: "no"))]), (order[2], [(3, complete)]),
        ] as [(Int, [(Double, Status.Outcome)])] {
            var status = Status()
            for (hours, outcome) in attempts {
                let start = Date.now - hours * 3600
                status.record(.init(start: start, end: start, outcome: outcome))
            }
            try store(index).write(status, to: FileName.status)
        }
        let (root, jobs) = (test.root, ids.indices.map(job))
        let waiting = Waiting()
        let starts = try await withThrowingTaskGroup(of: (Int, Date?).self) { group in
            // Another backup runs until all three wait.
            let hasTurn = DispatchSemaphore(value: 0)
            group.addTask {
                try await onOwnThread { _ in
                    _ = try BackupLock.inTurn(in: root, onWait: {}, shouldStop: { nil }) {
                        hasTurn.signal()
                        while waiting.jobs.withLock({ $0.count < 3 }) { usleep(20_000) }
                    }
                    return (-1, nil)
                }
            }
            _ = try await onOwnThread { _ in hasTurn.wait() }
            for index in jobs.indices {
                var job = jobs[index]
                // However slow this Mac is.
                job.patience = .max
                group.addTask { [job] in
                    try await onOwnThread { _ in
                        let status = try job.run(onProgress: {
                            guard $0.phase == .waiting else { return }
                            _ = waiting.jobs.withLock { $0.insert(index) }
                        })
                        return (index, status.lastAttempt?.start)
                    }
                }
            }
            return try await group.reduce(into: [Int: Date]()) { $0[$1.0] = $1.1 }
        }
        #expect(starts.sorted { $0.value < $1.value }.map(\.key) == order)
    }

    /// If the Mac loses power now, nothing else is saved. After the restart, all jobs begin at the same moment.
    @Test func aBackupThatIsCutOffHasHadItsTurn() throws {
        let start = Date.now - 3600
        var hadABackup = Status()
        hadABackup.record(.init(start: start, end: start, outcome: complete))
        for index in [1, 2] { try store(index).write(hadABackup, to: FileName.status) }
        let saved = test.saved
        let isFirstAgain = Mutex<[Bool]>([])
        _ = try job(0).run(onProgress: { [ids] progress in
            guard progress.phase == .backingUp else { return }
            // Its job is there, so it counts as one that waits.
            let givesWay = [1, 2].map { index in
                var line = WaitingLine(saved: saved, id: ids[index])
                return line.givesWay(now: .now)
            }
            isFirstAgain.withLock { $0 += givesWay }
        })
        let answers = isFirstAgain.withLock { $0 }
        #expect(!answers.isEmpty && !answers.contains(true))
    }

    /// Another process that has the lock of a destination and does nothing any more, not even end.
    private func suspendedJob(_ index: Int) throws -> Process {
        let ready = scratch.path(of: "ready")
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/perl")
        process.arguments = [
            "-e",
            "use Fcntl ':flock'; open(F, '>>', $ARGV[0]); flock(F, LOCK_EX); open(R, '>', $ARGV[1]); close(R); sleep",
            try store(index).folder.appending(path: BackupLock.lockFile).path, ready,
        ]
        try process.run()
        while !FileManager.default.fileExists(atPath: ready) { usleep(20_000) }
        kill(process.processIdentifier, SIGSTOP)
        return process
    }

    /// It would come first, but never takes its turn.
    @Test func oneThatHangsWhileItWaitsDoesNotHoldUpTheOthersForEver() throws {
        _ = try job(1).run()
        let suspended = try suspendedJob(0)
        defer {
            kill(suspended.processIdentifier, SIGKILL)
            suspended.waitUntilExit()
        }
        var job = job(1)
        job.patience = 2
        let phases = Mutex<[BackupProgress.Phase]>([])
        let status = try job.run(onProgress: { progress in
            phases.withLock { $0.append(progress.phase) }
        })
        #expect(status.lastAttempt?.outcome == complete)
        #expect(phases.withLock { $0 }.prefix(2) == [.waiting, .preparing])
        #expect(try repositories[1].snapshots().count == 2)
        #expect(try BackupLock.isHeld(in: store(0)))
    }

    @Test func lettingAnotherOneGoFirstCanBeStopped() throws {
        let before = try job(1).run()
        let suspended = try suspendedJob(0)
        var job = job(1)
        job.patience = .max
        let asked = Atomic(0)
        let result = Result {
            try job.run(shouldStop: {
                asked.add(1, ordering: .relaxed).newValue < 3 ? nil : "You stopped it."
            })
        }
        kill(suspended.processIdentifier, SIGKILL)
        suspended.waitUntilExit()
        #expect(try result.get() == before && status(1) == before)
        // Now nobody comes first any more.
        #expect(try job.run().lastAttempt?.outcome == complete)
    }

    // MARK: - Each its own

    /// The others still thin out their old backups, too.
    @Test(arguments: 0..<3)
    func damageInOneRepositoryIsOnlyThere(damaged: Int) throws {
        let hour = Date(timeIntervalSince1970: 4_102_444_800)
        for index in ids.indices {
            var job = job(index)
            for minute in 0..<3 {
                job.now = { hour + Double(minute) * 60 }
                #expect(try job.run().lastAttempt?.outcome == complete)
            }
            #expect(try repositories[index].snapshots().count == 3)
        }
        let data = scratch.url.appending(path: "repo \(damaged)/data")
        for path in try FileManager.default.subpathsOfDirectory(atPath: data.path)
        where path.count > 64 {
            try FileManager.default.removeItem(at: data.appending(path: path))
        }
        for index in ids.indices {
            var job = job(index)
            var status = try #require(try status(index))
            status.planTidyUp(now: hour - 8 * 24 * 60 * 60, inDays: 7)
            try store(index).write(status, to: FileName.status)
            let before = try repositories[index].snapshots().count
            job.now = { hour + 600 }
            let result = try job.run()
            #expect((result.damage != nil) == (index == damaged))
            let after = try repositories[index].snapshots().count
            if index == damaged {
                #expect(result.lastAttempt?.outcome != complete && after == before + 1)
            } else {
                #expect(result.lastAttempt?.outcome == complete && after < before)
            }
        }
    }

    @Test func aSizeLimitCountsForItsDestinationOnly() throws {
        let start = Date(timeIntervalSince1970: 4_102_444_800)
        for repository in repositories {
            for day in (1...33).reversed() {
                if day > 31 { try scratch.writeRandomFile("source/big", megabytes: 3) }
                if day == 31 {
                    try FileManager.default.removeItem(atPath: scratch.path(of: "source/big"))
                }
                let time = start - Double(day) * 24 * 60 * 60
                let arguments = ResticArguments.backup(
                    sources: [test.source], host: try ThisMac.id(), time: time, parent: .nothing,
                    exclusions: ["--tag", "complete"], ignoreCtime: false)
                var restic = repository.restic
                restic.environment = ["TZ": "UTC"]
                #expect(try restic.run(arguments, onLine: { _ in }).code == 0)
            }
        }
        try change { $0.setSizeLimit(4_000_000, of: ids[1]) }
        for index in [2, 1, 0] {
            var job = job(index)
            var status = Status()
            status.planTidyUp(now: start, inDays: 7)
            try store(index).write(status, to: FileName.status)
            job.now = { start }
            #expect(try job.run().lastAttempt?.outcome == complete)
        }
        #expect(try repositories[1].snapshots().count < 34)
        #expect(try repositories[1].size(of: repositories[1].snapshots()) < 4_000_000)
        for index in [0, 2] {
            #expect(try repositories[index].snapshots().count == 34)
            #expect(try repositories[index].size(of: repositories[index].snapshots()) > 6_000_000)
        }
    }

    @Test func aDamagedStatusIsOnlyThatOfItsDestination() throws {
        for index in ids.indices { _ = try job(index).run() }
        let before = try ids.indices.map(status)
        try Data("{".utf8).write(to: store(1).folder.appending(path: FileName.status))
        #expect(try job(1).run().lastAttempt?.outcome == complete)
        for index in [0, 2] { #expect(try status(index) == before[index]) }
    }

    /// Nobody knows what to back up then, and an empty backup must not look like a good one.
    @Test(arguments: ["damaged", nil])
    func withoutSettingsNothingIsBackedUp(content: String?) throws {
        _ = try store(0)
        let file = test.root.folder.appending(path: FileName.config)
        try FileManager.default.removeItem(at: file)
        if let content { try Data(content.utf8).write(to: file) }
        for index in ids.indices {
            #expect(throws: DamagedSettings()) { try job(index).run() }
            #expect(try repositories[index].snapshots().isEmpty)
        }
    }

    @Test func whatIsTurnedOffOrNotInTheListIsNotBackedUp() throws {
        var unknown = job(0)
        unknown.id = UUID()
        #expect(throws: UnknownDestination()) { _ = try unknown.run() }
        #expect(try test.saved.folders().isEmpty)
        try change { $0.isTurnedOff = true }
        for index in ids.indices { #expect(throws: TurnedOff.self) { try job(index).run() } }
        // Copied to another Mac.
        try change { $0.host = "another Mac" }
        for index in ids.indices { #expect(throws: NotSetUp.self) { try job(index).run() } }
        for repository in repositories { #expect(try repository.snapshots().isEmpty) }
    }

    /// Only one downloads at a time, so nobody has to leave space for the others.
    @Test func eachBackupDownloadsIntoAllOfTheSpace() throws {
        try scratch.createICloudOnlyFile("source/large")
        #expect(truncate(scratch.path(of: "source/large"), 300) == 0)
        for index in ids.indices {
            var job = job(index)
            job.iCloud = .standIn
            job.eviction.system = .standIn
            job.eviction.evict = { _ in }
            job.freeSpace = { DownloadPlan.floor + 500 }
            #expect(try job.run().lastAttempt?.outcome == complete)
        }
    }

    /// macOS kills the job 60 seconds after a stop. By then it must have said how it went.
    /// Measured from the stop, because a time limit of the test also counts how long it waits until it may begin.
    @Test func aStoppedBackupThatNeedsLongIsNotKilledTooEarlyAndNeverTooLate() throws {
        #expect(ResticRunner.usualTimeToStop >= 30)
        let stopRequest = StopRequest(grace: 0) { "stop" }
        #expect(stopRequest.timeLeft() == ResticRunner.usualTimeToStop)
        _ = stopRequest.now()
        usleep(100_000)
        // For all commands together.
        #expect(stopRequest.timeLeft() < ResticRunner.usualTimeToStop - 0.09)

        var slow = job(0)
        let marker = scratch.path(of: "slow")
        // As over a slow line: it still finishes its files.
        slow.restic = try scratch.wrappedRestic(
            """
            if [ $command = backup ]; then
              trap 'sleep 13; touch \(marker)-done; exit 130' INT
              touch '\(marker)'
              while :; do sleep 0.1; done
            fi
            """)
        let asked = Mutex<ContinuousClock.Instant?>(nil)
        let status = try slow.run(shouldStop: {
            guard FileManager.default.fileExists(atPath: marker) else { return nil }
            asked.withLock { $0 = $0 ?? .now }
            return "You stopped it."
        })
        let begin = try #require(asked.withLock { $0 })
        #expect(begin.duration(to: .now) < .seconds(55))
        #expect(status.lastAttempt?.outcome == .failed(reason: "You stopped it."))
        #expect(FileManager.default.fileExists(atPath: marker + "-done"))
    }

    /// With the real time limit. The rest of the minute is for saving what has happened.
    @Test func aBackupThatDoesNotStopIsKilledInTime() throws {
        let marker = scratch.path(of: "deaf")
        var deaf = job(0)
        deaf.restic = try scratch.wrappedRestic(
            """
            if [ $command = backup ]; then
              trap '' INT
              touch '\(marker)'
              while :; do sleep 0.1; done
            fi
            """)
        let asked = Mutex<ContinuousClock.Instant?>(nil)
        let status = try deaf.run(shouldStop: {
            guard FileManager.default.fileExists(atPath: marker) else { return nil }
            asked.withLock { $0 = $0 ?? .now }
            return "You stopped it."
        })
        let begin = try #require(asked.withLock { $0 })
        #expect(begin.duration(to: .now) < .seconds(55))
        #expect(status.lastAttempt?.outcome == .failed(reason: "You stopped it."))
        #expect(try self.status(0) == status)
    }
}
