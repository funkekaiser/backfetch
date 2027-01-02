import Foundation
import Testing

@testable import BackfetchCore

struct StatusTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let missed = MissedItem(path: "/Users/example/a", reason: "no")

    private func hoursAgo(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }

    /// A status after attempts that each took a minute.
    private func status(_ attempts: (hoursAgo: Double, outcome: Status.Outcome)...) -> Status {
        var status = Status()
        for attempt in attempts {
            let start = hoursAgo(attempt.hoursAgo)
            status.record(.init(start: start, end: start + 60, outcome: attempt.outcome))
        }
        return status
    }

    @Test func onlyACompleteBackupCountsAsComplete() {
        var status = status((9, .complete(vanished: [])))
        #expect(status.lastComplete == hoursAgo(9))
        #expect(status.lastSnapshot == hoursAgo(9))

        status.record(.init(start: hoursAgo(5), end: now, outcome: .incomplete(missed: [missed])))
        #expect(status.lastComplete == hoursAgo(9))
        #expect(status.lastSnapshot == hoursAgo(5))

        for outcome in [Status.Outcome.failed(reason: "no"), .waitingForDisk] {
            status.record(.init(start: hoursAgo(1), end: now, outcome: outcome))
            #expect(status.lastComplete == hoursAgo(9))
            #expect(status.lastSnapshot == hoursAgo(5))
            #expect(status.lastAttempt?.outcome == outcome)
        }
    }

    @Test func takesOverEachBackupResultUnchanged() {
        #expect(
            Status.Outcome(.complete(snapshotID: "x", vanished: ["/a"]), isDamaged: false)
                == .complete(vanished: ["/a"]))
        for isDamaged in [false, true] {
            #expect(
                Status.Outcome(.incomplete(snapshotID: "x", missed: [missed]), isDamaged: isDamaged)
                    == .incomplete(missed: [missed]))
            #expect(
                Status.Outcome(.failed(reason: "no"), isDamaged: isDamaged)
                    == .failed(reason: "no"))
        }
    }

    @Test func noBackupIsCompleteWhileThereIsDamage() {
        #expect(
            Status.Outcome(.complete(snapshotID: "x"), isDamaged: true) == .incomplete(missed: []))
    }

    @Test(
        arguments: [
            .complete(vanished: ["/a"]), .incomplete(missed: [.init(path: "/a", reason: "no")]),
            .failed(reason: "no"), .stopped, .waitingForDisk, .waitingForWiFi,
        ] as [Status.Outcome])
    func survivesBeingSaved(outcome: Status.Outcome) throws {
        var status = status((1.23456, outcome))
        status.planTidyUp(now: now, problem: "no space", kind: .space, inDays: 1)
        status.beginTurn(at: now + 1.23456)
        let data = try JSONEncoder().encode(status)
        #expect(try JSONDecoder().decode(Status.self, from: data) == status)
    }

    /// A turn without a result, for example because of a power cut, is no backup.
    @Test func aTurnAloneIsNoBackup() {
        var status = Status()
        status.beginTurn(at: now - 60)
        #expect(status.lastAttempt == nil && status.lastSnapshot == nil)
        #expect(status.isCompleteBackupTooOld(now: now))
        #expect(status.summary(now: now) == Status().summary(now: now))
        #expect(status.shown(addedOn: now - 8 * 24 * 3600, now: now).isFirstBackupOverdue == true)
        #expect(Schedule.isDue(now: now, status: status))
    }

    /// The words can change, and a problem of another kind can have the same ones.
    @Test func onlyTheKindOfAProblemCounts() throws {
        var status = status((1, .complete(vanished: [])))
        status.recordStoppedTidyUp(now: now)
        let words = try #require(status.tidyUpProblem)
        status.planTidyUp(now: now, problem: Explanation(words), inDays: 1)
        #expect(status.needsAttention(now: now))
        status.recordEnoughSpace()
        #expect(status.tidyUpProblem == words)
        status.planTidyUp(now: now, problem: "full", kind: .space, inDays: 1)
        // A stop solves nothing.
        status.recordStoppedTidyUp(now: now)
        #expect(status.tidyUpProblem == "full" && status.needsAttention(now: now))
        status.recordEnoughSpace()
        #expect(status.tidyUpProblem == nil && !status.isTidyUpDue(now: now))
    }

    /// A file from the first version. Never change it: every later version has to understand it.
    @Test func readsAStatusOfTheFirstVersion() throws {
        let url = try #require(
            Bundle.module.url(
                forResource: "status-1", withExtension: "json", subdirectory: "Fixtures"))
        let status = try JSONDecoder().decode(Status.self, from: Data(contentsOf: url))
        let start = now
        #expect(
            status.lastAttempt
                == .init(
                    start: start, end: start + 90,
                    outcome: .incomplete(missed: [
                        .init(path: "/Users/example/a", reason: "no"),
                        .init(path: "/Users/example/b.dmg", reason: "in use"),
                    ])))
        #expect(status.lastSnapshot == start && status.lastComplete == start - 3600)
        #expect(status.nextTidyUp == start + 24 * 3600)
        #expect(status.damage == "pack x does not exist" && status.tidyUpProblem == "no space")
    }

    /// The same for all outcomes, and for a status without anything that is optional.
    @Test(
        arguments: [
            (#"{"complete":{"vanished":["/a"]}}"#, .complete(vanished: ["/a"])),
            (#"{"incomplete":{"missed":[]}}"#, .incomplete(missed: [])),
            (#"{"failed":{"reason":"no"}}"#, .failed(reason: "no")),
            (#"{"waitingForDisk":{}}"#, .waitingForDisk),
            (#"{"waitingForWiFi":{}}"#, .waitingForWiFi),
        ] as [(String, Status.Outcome)])
    func readsAllOutcomesOfTheFirstVersion(json: String, outcome: Status.Outcome) throws {
        let text = """
            {"lastAttempt":{"end":1,"outcome":\(json),"start":0}}
            """
        let status = try JSONDecoder().decode(Status.self, from: Data(text.utf8))
        #expect(status.lastAttempt?.outcome == outcome)
    }

    @Test(arguments: [(1, false), (168, false), (168.1, true), (-1, true)] as [(Double, Bool)])
    func warnsAfterAWeek(hours: Double, tooOld: Bool) {
        let status = status((hours, .complete(vanished: [])))
        #expect(status.isCompleteBackupTooOld(now: now) == tooOld)
    }

    @Test func newerIncompleteBackupsDoNotHideThatTheCompleteOneIsTooOld() {
        #expect(
            status((200, .complete(vanished: [])), (1, .incomplete(missed: [missed])))
                .isCompleteBackupTooOld(now: now))
        #expect(status((1, .incomplete(missed: []))).isCompleteBackupTooOld(now: now))
        #expect(Status().isCompleteBackupTooOld(now: now))
    }

    @Test func theMostImportantProblemComesFirstAndNoneIsLeftOut() {
        let many = (1...5).map { MissedItem(path: "/\($0)", reason: "no") }
        var status = status((1, .incomplete(missed: many)))
        status.damage = "pack x does not exist"
        status.planTidyUp(now: now, problem: "no\nspace", inDays: 1)
        #expect(
            status.summary(now: now) == """
                The last check found damage in your stored backups, so some files may not be restorable from them. \
                The files on this Mac are not affected. If this is your only backup location, add another one in Settings. Old \
                backups are being kept. The last backup is incomplete (1 hour ago). Not backed up properly: “/1”, “/2”, \
                “/3” and 2 more. “Show Missed Files…” in the Backfetch menu says why, and what you can do. There is no complete backup yet. Old backups are not being removed: no \
                space. The next try is in 24 hours at the earliest.
                """)
    }

    /// Otherwise it would look as if a higher limit or more space had changed nothing.
    @Test func aProblemOfTheCleanUpSaysWhenTheNextTryIs() {
        var status = status((1, .complete(vanished: [])))
        status.planTidyUp(now: hoursAgo(1), problem: "no", inDays: 7)
        #expect(
            status.summary(now: now).hasSuffix(
                "being removed: no. The next try is in 6 days at the earliest."))
        status.planTidyUp(now: hoursAgo(25), problem: "no", inDays: 1)
        #expect(
            status.summary(now: now).hasSuffix(
                "being removed: no. The next try is with the next backup.")
        )
    }

    /// It is still named, but nothing is wrong.
    @Test func aStoppedCleanUpIsNoAlarm() {
        var status = status((1, .complete(vanished: [])))
        status.recordStoppedTidyUp(now: now)
        #expect(!status.isTidyUpDue(now: now, isSpaceShort: true))
        let words =
            "Old backups are not being removed: The last clean-up was stopped before it finished. "
            + "The next try is in 24 hours at the earliest."
        #expect(!status.needsAttention(now: now) && status.summary(now: now).hasSuffix(words))
        #expect(Situation.idle(status).dog(now: now) == .asleep)
        #expect(Situation.stopped(status).details(now: now).hasSuffix("by itself. " + words))
        status.planTidyUp(now: now, problem: "no answer", inDays: 1)
        #expect(status.needsAttention(now: now))
    }

    /// Otherwise nobody would hear of a clean-up that never gets to its end.
    @Test func aCleanUpThatIsStoppedAgainAndAgainIsAnAlarm() {
        var status = status((1, .complete(vanished: [])))
        status.recordStoppedTidyUp(now: now)
        #expect(!status.needsAttention(now: now) && !status.isTidyUpDue(now: now))
        for _ in 1...2 {
            status.recordStoppedTidyUp(now: now)
            #expect(status.needsAttention(now: now))
            #expect(status.summary(now: now).contains("was stopped several times"))
        }
        status.recordStoppedTidyUp(now: now, isDamageSuspected: true)
        #expect(status.isTidyUpDue(now: now))
        // A higher size limit still counts at once.
        status.recordStoppedTidyUp(now: now, sizeLimit: 100)
        #expect(status.isTidyUpDue(now: now, sizeLimit: 101))
        #expect(!status.isTidyUpDue(now: now, sizeLimit: 100))
    }

    private let connect =
        "Connect the backup disk to go on. The next backup then starts by itself."

    @Test func withoutTheDiskTheLastGapIsStillNamed() {
        let gap = Status.Outcome.incomplete(missed: [missed])
        let words =
            "The last backup is incomplete (2 hours ago). Not backed up properly: “\(missed.path)”. “Show Missed "
            + "Files…” in the Backfetch menu says why, and what you can do."
        #expect(
            status((5, .complete(vanished: [])), (2, gap), (1, .waitingForDisk)).brief(now: now)
                == "\(connect) The last backup was incomplete. Last complete backup: 5 hours ago.")
        #expect(
            status((5, .complete(vanished: [])), (2, gap), (1, .waitingForDisk)).summary(now: now)
                == "\(connect) \(words) Last complete backup: 5 hours ago.")
        #expect(status((2, gap), (1, .waitingForDisk)).summary(now: now).contains(words))
        #expect(
            !status((5, gap), (2, .complete(vanished: [])), (1, .waitingForDisk))
                .summary(now: now).contains("incomplete"))
    }

    /// Otherwise unplugging the disk would hide it for up to a week.
    @Test func withoutTheDiskTheLastFailureIsStillNamed() {
        let failed = Status.Outcome.failed(reason: "no space")
        let words = "The last backup failed (2 hours ago): no space."
        for before in [Status.Outcome.complete(vanished: []), .incomplete(missed: [missed])] {
            let waiting = status(
                (5, before), (2, failed), (1, .waitingForDisk), (0.5, .waitingForDisk))
            let summary = waiting.summary(now: now)
            #expect(summary.hasPrefix("\(connect) \(words)"))
            // That was the one before.
            #expect(!summary.contains("incomplete"))
            var later = waiting
            later.record(.init(start: hoursAgo(0.3), end: now, outcome: before))
            later.record(.init(start: hoursAgo(0.1), end: now, outcome: .waitingForDisk))
            #expect(!later.summary(now: now).contains("failed"))
        }
    }

    /// Like a disk that is away.
    @Test func onAHotspotTheLastFailureIsStillNamed() {
        let text = status(
            (5, .complete(vanished: [])), (2, .failed(reason: "no space")), (1, .waitingForWiFi)
        ).summary(now: now)
        #expect(
            text
                == "The last backup failed (2 hours ago): no space. This Mac was online through a hotspot. The next backup "
                + "starts within an hour of being back on Wi-Fi, or at once with “Back Up Now”. Last complete backup: "
                + "5 hours ago.")
    }

    /// A stop solves nothing. Without its reason, nobody would know what to do about the problem before it.
    @Test(arguments: [false, true])
    func aStopHidesNoProblemFromBefore(isFailure: Bool) {
        let before: Status.Outcome =
            isFailure ? .failed(reason: "no keys", details: "401") : .incomplete(missed: [missed])
        var status = status(
            (9, .complete(vanished: [])), (4, before), (3, .stopped), (2, .stopped),
            (1, .waitingForWiFi), (0.5, .waitingForWiFi))
        #expect(status.decisiveOutcome == before && status.needsAttention(now: now))
        #expect(status.summary(now: now).contains(isFailure ? "no keys" : missed.path))
        #expect(status.details == (isFailure ? "401" : nil))
        // Only a new backup solves it.
        status.record(.init(start: now, end: now, outcome: .complete(vanished: [])))
        status.record(.init(start: now, end: now, outcome: .stopped))
        #expect(status.details == nil)
        status.record(.init(start: now, end: now, outcome: .waitingForWiFi))
        #expect(!status.needsAttention(now: now))
    }

    /// Next to the words about the stop, the reason of another problem would only confuse.
    @Test func directlyAfterAStopOnlyThatIsExplained() {
        let status = status((4, .failed(reason: "no keys", details: "401")), (3, .stopped))
        #expect(status.details == nil && status.summary(now: now).contains("was stopped"))
    }

    @Test func aStoppedBackupIsNotCalledFailed() {
        let words = """
            The last backup was stopped before it was finished (2 hours ago). This happens, for example, when the Mac \
            is switched off. Any backups made before are still there, and Backfetch starts the next one by itself.
            """
        let stopped = Status.Outcome.stopped
        let all = "\(words) Last complete backup: 5 hours ago."
        let complete = Status.Outcome.complete(vanished: [])
        #expect(status((5, complete), (2, stopped)).summary(now: now) == all)
        #expect(
            status((5, complete), (2, stopped), (1, .waitingForDisk)).summary(now: now)
                == "\(connect) \(all)")
    }

    @Test func aRaisedSizeLimitIsTriedWithTheNextBackup() {
        var status = status((1, .complete(vanished: [])))
        status.planTidyUp(now: now, problem: "too little space", inDays: 1, sizeLimit: 100)
        let (wait, next) = (
            "The next try is in 24 hours at the earliest.",
            "The next backup tries to make room again."
        )
        for limit in [nil, 50, 100] as [Int64?] {
            #expect(status.shown(withSizeLimit: limit) == status)
            #expect(status.summary(now: now).hasSuffix(wait))
        }
        let raised = status.shown(withSizeLimit: 101)
        #expect(raised.summary(now: now).hasSuffix(next) && raised.needsAttention(now: now))
        // While there is damage, nothing is removed, whatever the limit is.
        status.damage = "pack x"
        #expect(status.shown(withSizeLimit: 101) == status)
    }

    private func due(daysAgo: Double, problem: String? = nil) -> Status {
        var status = Status()
        status.planTidyUp(
            now: hoursAgo(daysAgo * 24), problem: problem.map { Explanation($0) },
            inDays: problem == nil ? 7 : 1)
        return status
    }

    /// The last one is from a time when the clock was wrong.
    @Test(
        arguments: [
            (6.9, nil, false), (7, nil, true), (0.9, "no", false), (1, "no", true), (-1, nil, true),
        ]
            as [(Double, String?, Bool)])
    func tidiesUpWeeklyAndTriesAgainADayAfterAProblem(
        daysAgo: Double, problem: String?, isDue: Bool
    ) {
        #expect(due(daysAgo: daysAgo, problem: problem).isTidyUpDue(now: now) == isDue)
        #expect(Status().isTidyUpDue(now: now))
    }

    @Test func ifSpaceRunsOutItIsDueAtOnceUnlessThereIsAProblem() {
        #expect(due(daysAgo: 0).isTidyUpDue(now: now, isSpaceShort: true))
        #expect(!due(daysAgo: 0.9, problem: "no").isTidyUpDue(now: now, isSpaceShort: true))
        var status = due(daysAgo: 0)
        status.damage = "pack x is damaged"
        #expect(!status.isTidyUpDue(now: now, isSpaceShort: true))
    }

    @Test func aHigherSizeLimitLetsTheCleanUpTryAgain() throws {
        var status = Status()
        status.planTidyUp(now: now, problem: "no", inDays: 1, sizeLimit: 100)
        status = try JSONDecoder().decode(Status.self, from: JSONEncoder().encode(status))
        for limit in [nil, 99, 100] as [Int64?] {
            #expect(!status.isTidyUpDue(now: now, sizeLimit: limit, isSpaceShort: true))
        }
        #expect(status.isTidyUpDue(now: now, sizeLimit: 101))
        // More space solves no damage.
        status.damage = "pack x is damaged"
        #expect(!status.isTidyUpDue(now: now, sizeLimit: 101))
        status.damage = nil
        status.planTidyUp(now: now, inDays: 7)
        #expect(!status.isTidyUpDue(now: now, sizeLimit: 101))
    }

    /// But not after every backup, for a sign that never goes away.
    @Test func aSignOfDamageBringsTheCheckForward() {
        var status = due(daysAgo: 1)
        status.suspectDamage(now: now)
        #expect(status.isTidyUpDue(now: now))
        status = due(daysAgo: 0.1, problem: "no")
        status.suspectDamage(now: now)
        #expect(!status.isTidyUpDue(now: now))
    }

    /// Whatever is known about the backups from before can still be true.
    @Test func aCheckThatIsAskedForHidesNothing() {
        var status = due(daysAgo: 0.1, problem: "no")
        status.damage = "pack x does not exist"
        status.requireCheck()
        #expect(status.isTidyUpDue(now: now))
        #expect(status.tidyUpProblem == "no" && status.damage != nil)
    }

    /// Only a check without damage ends it. Until then, nothing puts it off without a word.
    @Test func aCheckThatIsNeededStaysDueUntilItIsClean() {
        var status = due(daysAgo: 0.1)
        status.requireCheck()
        status.recordTidyUpCutOffByHotspot(now: now)
        #expect(status.isTidyUpDue(now: now))
        status.recordStoppedTidyUp(now: now)
        #expect(status.isTidyUpDue(now: now))
        status.postponeTidyUp(now: now)
        #expect(status.isTidyUpDue(now: now))
        status.recordCleanCheck()
        status.postponeTidyUp(now: now)
        #expect(!status.isTidyUpDue(now: now))
    }

    @Test func summarisesEachState() {
        #expect(Status().summary(now: now) == "No backup yet.")
        #expect(
            status((2, .complete(vanished: []))).summary(now: now)
                == "The last backup was complete (2 hours ago).")
        #expect(
            status((0.5, .complete(vanished: ["/a"]))).summary(now: now)
                == """
                The last backup was complete (30 minutes ago). 1 file was deleted \
                or moved while it ran.
                """)
        #expect(
            status((200, .complete(vanished: []))).summary(now: now)
                == "The last backup was complete (8 days ago). A new one is overdue.")
        #expect(
            status((13 * 24, .complete(vanished: [])), (1, .incomplete(missed: [missed, missed])))
                .summary(now: now)
                    == """
                    The last backup is incomplete (1 hour ago). Not backed up properly: \
                    “/Users/example/a”, “/Users/example/a”. “Show Missed Files…” in the Backfetch menu says why, and what you can do. \
                    Last complete backup: 13 days ago. A new one is overdue.
                    """)
        #expect(
            status((0, .incomplete(missed: []))).summary(now: now)
                == """
                The last backup is incomplete (just now). There is a backup, but something may be missing \
                from it, and Backfetch does not know what. The next backup tries again. \
                There is no complete backup yet.
                """)
        #expect(
            status((5, .complete(vanished: [])), (1, .failed(reason: "wrong\npassword")))
                .summary(now: now)
                    == """
                    The last backup failed (1 hour ago): wrong password. \
                    Last complete backup: 5 hours ago.
                    """)
        #expect(
            status((50, .complete(vanished: [])), (1, .waitingForDisk)).summary(now: now)
                == """
                \(connect) Last complete backup: 2 days ago.
                """)
        #expect(
            status((200, .complete(vanished: [])), (1, .waitingForDisk)).summary(now: now)
                == """
                \(connect) Last complete backup: 8 days ago. \
                A new one is overdue.
                """)
    }
}
