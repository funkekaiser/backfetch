import BackfetchTestSupport
import Foundation
import Testing

@testable import BackfetchCore
@testable import BackfetchEngine

/// A server in place of the backup disk: a script gives the folder of the test to the real restic.
extension BackupJobTests {
    private func setUpServer() throws -> Repository {
        let repository = try setUp()
        var changed = try configuration()
        changed.destination = .sftp(
            try .init(
                user: "me", host: "backup.example.com", port: 22, path: "a",
                hostKey: try #require(SSHHostKey(rawValue: Self.hostKey))))
        try save(changed)
        return repository
    }

    private static let hostKey =
        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcH"

    /// - Parameter script: can step in, see ``Scratch/wrappedRestic(_:)``.
    private func serverJob(_ script: String = "") throws -> BackupJob {
        var job = job
        job.installation.restic = try scratch.wrappedRestic(
            """
            [ "$1" = --repo ] && shift 2
            while [ "$1" = -o ]; do shift 2; done
            set -- --repo '\(scratch.path(of: "repo"))' "$@"
            \(script)
            """)
        return job
    }

    private func isThere(_ marker: String) -> Bool {
        FileManager.default.fileExists(atPath: marker)
    }

    @Test func aServerWaitsForWiFi() throws {
        let repository = try setUpServer()
        let job = try serverJob()
        let status = try job.run(isOnHotspot: { true })
        #expect(status.lastAttempt?.outcome == .waitingForWiFi)
        #expect(!isThere(scratch.path(of: "calls")))
        // It had no turn, so it does not lose its place in line.
        #expect(status.lastTurn == nil)
        #expect(Schedule.isDue(now: .now, status: status))
        #expect(try store.read(Status.self, from: FileName.status) == status)

        // Back on Wi-Fi, or asked for by the user.
        #expect(
            try job.run(isOnHotspot: { false }).lastAttempt?.outcome == .complete(vanished: []))
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
        #expect(try repository.snapshots().count == 2)
    }

    /// The wait does not hide that the backup before it was cut off, for example by a power cut.
    @Test func aBackupThatWasCutOffIsNotForgottenOnAHotspot() throws {
        _ = try setUpServer()
        let job = try serverJob()
        _ = try job.run()
        try changeStatus { $0.beginTurn(at: .now) }
        let status = try job.run(isOnHotspot: { true })
        #expect(status.lastAttempt?.outcome == .waitingForWiFi)
        #expect(status.lastTry?.outcome == .stopped)
    }

    @Test func aDiskDoesNotCareAboutAHotspot() throws {
        try setUp()
        #expect(try job.run(isOnHotspot: { true }).lastAttempt?.outcome == .complete(vanished: []))
    }

    /// The connection can change at any time, also while another backup has its turn.
    @Test func itAsksAgainWhenItHasItsTurn() async throws {
        _ = try setUpServer()
        let job = try serverJob()
        let store = store
        let status = try job.run(isOnHotspot: {
            // It is there from the moment of its turn on.
            (try? store.read(BackupProgress.self, from: FileName.progress)) != nil
        })
        #expect(status.lastAttempt?.outcome == .waitingForWiFi)
        #expect(status.lastTurn == nil && !isThere(scratch.path(of: "calls")))
    }

    /// It is no failure, whatever restic says about the end of the connection, and also if the hotspot is gone again
    /// before restic has ended.
    @Test(arguments: ["", "ssh command exited: Broken pipe", "dial tcp: no route to host"])
    func aHotspotDuringTheBackupStopsIt(words: String) throws {
        let repository = try setUpServer()
        let marker = scratch.path(of: "changed")
        let ended = scratch.path(of: "ended")
        let job = try serverJob(
            words.isEmpty
                ? """
                if [ $command = backup ]; then
                  trap 'touch "\(ended)"; sleep 2; exit 130' INT
                  touch '\(marker)'
                  while :; do sleep 0.1; done
                fi
                """
                : """
                if [ $command = backup ]; then
                  touch '\(marker)'
                  echo '{"message_type":"exit_error","code":1,"message":"Fatal: \(words)"}' >&2
                  exit 1
                fi
                """)
        let status = try job.run(isOnHotspot: { isThere(marker) && !isThere(ended) })
        #expect(status.lastAttempt?.outcome == .waitingForWiFi)
        #expect(status.failures == nil && !status.isTidyUpFailing)
        #expect(!Situation.idle(status).needsAttention(now: .now))
        #expect(try repository.snapshots().isEmpty)
        #expect(Schedule.isDue(now: .now, status: status))
    }

    /// What is certainly something else stays a failure, and so does everything while the connection is as before.
    @Test(arguments: [("invalid data returned", true), ("ssh command exited: Broken pipe", false)])
    func aHotspotHidesNoRealFailure(words: String, isOnHotspot: Bool) throws {
        _ = try setUpServer()
        let marker = scratch.path(of: "changed")
        let job = try serverJob(
            """
            if [ $command = backup ]; then
              touch '\(marker)'
              echo '{"message_type":"exit_error","code":1,"message":"Fatal: \(words)"}' >&2
              exit 1
            fi
            """)
        let status = try job.run(isOnHotspot: { isOnHotspot && isThere(marker) })
        guard case .failed(_, let details) = status.lastAttempt?.outcome else {
            Issue.record("expected a failure, got \(status)")
            return
        }
        #expect(details?.contains(words) == true)
    }

    /// The backup is good. The check is still due, and nobody is told that something went wrong, however often it happens.
    @Test(arguments: [true, false])
    func aHotspotDuringTheCleanUpIsNoProblem(isStopped: Bool) throws {
        let repository = try setUpServer()
        let marker = scratch.path(of: "changed")
        let job = try serverJob(
            """
            if [ $command = check ] && [ ! -e '\(scratch.path(of: "home"))' ]; then
              trap 'exit 130' INT
              touch '\(marker)'
              \(isStopped ? "while :; do sleep 0.1; done" : "echo 'Fatal: ssh command exited' >&2; exit 1")
            fi
            """)
        for _ in 1...2 {
            try? FileManager.default.removeItem(atPath: marker)
            let status = try job.run(isOnHotspot: { isThere(marker) })
            #expect(status.lastAttempt?.outcome == .complete(vanished: []))
            #expect(status.tidyUpProblem == nil && status.isTidyUpDue(now: .now))
        }
        try scratch.write("", to: "home")
        #expect(try !job.run(isOnHotspot: { false }).isTidyUpDue(now: .now))
        // Several of the same hour are thinned out.
        #expect(try repository.snapshots().count < 3)
    }

    /// A single time is no problem. But damage could stay unnoticed if nobody heard that there was never a check.
    @Test func ifNoCheckEndsForWeeksTheUserIsTold() throws {
        _ = try setUpServer()
        let marker = scratch.path(of: "changed")
        var job = try serverJob(
            """
            if [ $command = check ] && [ ! -e '\(scratch.path(of: "home"))' ]; then
              trap 'exit 130' INT
              touch '\(marker)'
              while :; do sleep 0.1; done
            fi
            """)
        let start = Date.now
        for (day, isProblem) in [(0.0, false), (7, false), (13.9, false), (14.1, true), (15, true)]
        {
            try? FileManager.default.removeItem(atPath: marker)
            job.now = { start + day * 24 * 3600 }
            let status = try job.run(isOnHotspot: { isThere(marker) })
            #expect(status.lastAttempt?.outcome == .complete(vanished: []))
            #expect(status.isTidyUpFailing == isProblem, "\(day)")
            #expect(status.needsAttention(now: job.now()) == isProblem)
            #expect(status.tidyUpProblem?.contains("hotspot") == (isProblem ? true : nil))
            #expect(status.isTidyUpDue(now: job.now() + 60))
        }
        try scratch.write("", to: "home")
        #expect(try job.run(isOnHotspot: { false }).tidyUpProblem == nil)
    }

    /// What a check has found before it was stopped, and whether that is a sign of damage.
    enum Finding: CaseIterable {
        case missingFile, missingFileAfterAGreeting
        /// restic then takes every file for missing.
        case brokenConnection
        /// What a stop makes of an intact repository.
        case onlyAfterTheStop, nothing

        var isDamage: Bool { self == .missingFile || self == .missingFileAfterAGreeting }
    }

    /// Otherwise the user could rely on the backups for weeks, although restic has already missed a file. Nobody knows for
    /// sure without the rest of the check, so it is not called damage.
    @Test(arguments: Finding.allCases, [true, false])
    func aStoppedCheckDoesNotForgetWhatItHasFound(finding: Finding, isHotspot: Bool) throws {
        let repository = try setUpServer()
        try scratch.writeRandomFile("source/big", megabytes: 1)
        #expect(try serverJob().run().damage == nil)
        let removals = try scratch.calls(of: "prune")
        try makeTidyUpDue()
        // The one with the contents.
        let name = try #require(try scratch.dataFiles().max { $0.value < $1.value }).key
        let file = scratch.path(of: "repo/data/\(name)")
        try FileManager.default.moveItem(atPath: file, toPath: scratch.path(of: "away"))
        let marker = scratch.path(of: "checking")
        // The real words about the file, but then the check takes longer.
        let missing = """
            '\(scratch.restic().executable.path)' "$@" 2>&1 | grep -m 1 'does not exist'
            """
        func error(_ message: String) -> String {
            #"printf '%s\n' '{"message_type":"error","message":"\#(message)"}'"#
        }
        let greeting = error("subprocess ssh: Hello")
        let broken = error("List(data) failed: ssh command exited: exit status 255")
        let canceled = error("error for tree b76599a9:")
        let (before, after): ([String], [String]) =
            switch finding {
            case .missingFile: ([missing], [])
            case .missingFileAfterAGreeting: ([greeting, missing], [])
            case .brokenConnection: ([broken, missing], [])
            case .onlyAfterTheStop: ([], [missing, canceled])
            case .nothing: ([], [])
            }
        let job = try serverJob(
            """
            if [ $command = check ]; then
              after() {
                \((after + ["exit 130"]).joined(separator: "\n"))
              }
              trap after INT
              \(before.joined(separator: "\n"))
              touch '\(marker)'
              while :; do sleep 0.1; done
            fi
            """)
        let status = try job.run(
            shouldStop: { !isHotspot && isThere(marker) ? "You stopped it." : nil },
            isOnHotspot: { isHotspot && isThere(marker) })
        #expect(status.isTidyUpFailing == finding.isDamage, "\(status)")
        #expect(status.needsAttention(now: .now) == finding.isDamage)
        #expect(
            status.tidyUpProblem?.contains("signs of damage")
                == (finding.isDamage ? true : isHotspot ? nil : false))
        #expect(status.details?.contains("does not exist") == (finding.isDamage ? true : nil))
        // It is a good backup as far as anybody knows, and none was removed.
        #expect(status.damage == nil && status.lastAttempt?.outcome == .complete(vanished: []))
        #expect(try scratch.calls(of: "prune") == removals && repository.snapshots().count == 2)
        #expect(status.isTidyUpDue(now: .now) == (finding.isDamage || isHotspot))
        guard finding == .missingFile else { return }

        // The next stop does not hide it, and a whole check says how things are.
        try? FileManager.default.removeItem(atPath: marker)
        let next = try serverJob("[ $command = check ] && touch '\(marker)' && sleep 60").run(
            shouldStop: { isThere(marker) ? "You stopped it." : nil })
        #expect(next.isTidyUpFailing && next.tidyUpProblem == status.tidyUpProblem)
        try makeTidyUpDue()
        let last = try serverJob().run()
        #expect(last.damage?.contains("does not exist") == true)
    }

    /// A clean check settles the suspicion, also if the clean-up after it does not get to its end.
    @Test(arguments: [true, false])
    func aCleanCheckEndsTheSuspicionOfDamage(isHotspot: Bool) throws {
        _ = try setUpServer()
        #expect(try serverJob().run().damage == nil)
        try changeStatus {
            $0.planTidyUp(
                now: .now,
                problem: Explanation(RepositoryError.suspectedDamage("pack ab: does not exist")),
                kind: .suspectedDamage, inDays: 0)
        }
        let marker = scratch.path(of: "pruning")
        let status = try serverJob(
            """
            if [ $command = prune ]; then
              trap 'exit 130' INT
              touch '\(marker)'
              while :; do sleep 0.1; done
            fi
            """
        ).run(
            shouldStop: { !isHotspot && isThere(marker) ? "You stopped it." : nil },
            isOnHotspot: { isHotspot && isThere(marker) })
        // Otherwise this would test nothing.
        #expect(isThere(marker))
        #expect(!status.isTidyUpFailing && !status.needsAttention(now: .now), "\(status)")
        #expect(status.tidyUpProblem?.contains("damage") != true && status.details == nil)
    }

    /// The user can stop it too, and that is something else.
    @Test func aStopByTheUserIsNotTheHotspot() throws {
        _ = try setUpServer()
        let marker = scratch.path(of: "waiting")
        let job = try serverJob(
            """
            if [ $command = backup ]; then
              trap 'exit 130' INT
              touch '\(marker)'
              while :; do sleep 0.1; done
            fi
            """)
        let status = try job.run(
            shouldStop: { isThere(marker) ? "You stopped it." : nil }, isOnHotspot: { false })
        #expect(status.lastAttempt?.outcome == .stopped)
    }

    /// Whatever the connection of this Mac is, macOS has to answer.
    @Test func macOSKnowsTheConnection() {
        let start = ContinuousClock.now
        let hotspot = Hotspot()
        let answer = hotspot.isInUse()
        #expect(hotspot.isInUse() == answer && start.duration(to: .now) < .seconds(60))
    }
}
