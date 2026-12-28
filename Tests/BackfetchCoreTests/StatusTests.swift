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

    /// Its result was saved before the tidy-up, so the backup is there.
    @Test func aRunThatWasCutShortInTheTidyUpIsNotMentioned() {
        var status = status((3, .complete(vanished: [])))
        status.recordCutShort(start: hoursAgo(3))
        #expect(status.cutShort == nil)
        status.recordCutShort(start: hoursAgo(1))
        #expect(status.cutShort == hoursAgo(1))
    }

    @Test(
        arguments: [
            .complete(vanished: ["/a"]), .incomplete(missed: [.init(path: "/a", reason: "no")]),
            .failed(reason: "no"), .waitingForDisk,
        ] as [Status.Outcome])
    func survivesBeingSaved(outcome: Status.Outcome) throws {
        var status = status((1.23456, outcome))
        status.planTidyUp(now: now, wasCheckClean: true)
        let data = try JSONEncoder().encode(status)
        #expect(try JSONDecoder().decode(Status.self, from: data) == status)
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
                        .init(
                            path: "/Users/example/b.dmg", reason: "in use", hasDoubtfulCopy: true),
                    ])))
        #expect(status.lastSnapshot == start && status.lastComplete == start - 3600)
        #expect(status.nextTidyUp == start + 24 * 3600 && status.cleanChecks == 3)
        #expect(status.damage == "pack x does not exist" && status.tidyUpProblem == "no space")
        #expect(status.spaceFloor == 5_000_000_000 && status.unexpectedOutput == ["hello"])
        #expect(status.cutShort == start - 7200)
    }

    /// The same for all outcomes, and for a status without anything that is optional.
    @Test(
        arguments: [
            (#"{"complete":{"vanished":["/a"]}}"#, .complete(vanished: ["/a"])),
            (#"{"incomplete":{"missed":[]}}"#, .incomplete(missed: [])),
            (#"{"failed":{"reason":"no"}}"#, .failed(reason: "no")),
            (#"{"waitingForDisk":{}}"#, .waitingForDisk),
        ] as [(String, Status.Outcome)])
    func readsAllOutcomesOfTheFirstVersion(json: String, outcome: Status.Outcome) throws {
        let text = """
            {"cleanChecks":0,"lastAttempt":{"end":1,"outcome":\(json),"start":0},"unexpectedOutput":[]}
            """
        let status = try JSONDecoder().decode(Status.self, from: Data(text.utf8))
        #expect(status.lastAttempt?.outcome == outcome)
    }

    @Test(arguments: [(1, false), (72, false), (72.1, true), (-1, true)] as [(Double, Bool)])
    func warnsAfterThreeDays(hours: Double, tooOld: Bool) {
        let status = status((hours, .complete(vanished: [])))
        #expect(status.isCompleteBackupTooOld(now: now) == tooOld)
    }

    @Test func newerIncompleteBackupsDoNotHideThatTheCompleteOneIsTooOld() {
        #expect(
            status((100, .complete(vanished: [])), (1, .incomplete(missed: [missed])))
                .isCompleteBackupTooOld(now: now))
        #expect(status((1, .incomplete(missed: []))).isCompleteBackupTooOld(now: now))
        #expect(Status().isCompleteBackupTooOld(now: now))
    }

    @Test func aRunThatWasCutShortIsMentionedUntilThereIsASnapshot() {
        var status = Status()
        status.recordCutShort(start: hoursAgo(3))
        let note = "An earlier backup was cut short (3 hours ago)."
        #expect(status.summary(now: now) == "No backup yet. " + note)
        status.record(.init(start: now, end: now, outcome: .waitingForDisk))
        #expect(status.summary(now: now).hasSuffix(note))
        status.record(.init(start: now, end: now, outcome: .incomplete(missed: [])))
        #expect(!status.summary(now: now).contains("cut short"))
    }

    @Test func aProblemWithTheTidyUpIsMentioned() {
        var status = status((1, .complete(vanished: [])))
        status.tidyUpProblem = "no\nspace"
        #expect(
            status.summary(now: now)
                == "The last backup was complete (1 hour ago). "
                + "Old backups are not being removed: no space.")
    }

    @Test func damageComesFirst() {
        var status = status((1, .incomplete(missed: [])))
        status.damage = "pack x does not exist"
        #expect(
            status.summary(now: now).hasPrefix(
                "The stored backups are damaged, and some files may not be restorable: pack x"))
    }

    private func due(daysAgo: Double, wasCheckClean: Bool = true) -> Status {
        var status = Status()
        status.planTidyUp(now: hoursAgo(daysAgo * 24), wasCheckClean: wasCheckClean)
        return status
    }

    /// The last one is from a time when the clock was wrong.
    @Test(
        arguments: [
            (6.9, true, false), (7, true, true), (0.9, false, false), (1, false, true),
            (-1, true, true),
        ]
            as [(Double, Bool, Bool)])
    func tidiesUpWeeklyAndTriesAgainADayAfterACheckThatWasNotClean(
        daysAgo: Double, wasCheckClean: Bool, isDue: Bool
    ) {
        #expect(due(daysAgo: daysAgo, wasCheckClean: wasCheckClean).isTidyUpDue(now: now) == isDue)
        #expect(Status().isTidyUpDue(now: now))
    }

    /// But not after every backup, for a sign that never goes away.
    @Test func aSignOfDamageBringsTheCheckForward() {
        var status = due(daysAgo: 1)
        status.suspectDamage(now: now)
        #expect(status.isTidyUpDue(now: now))
        status = due(daysAgo: 0.1, wasCheckClean: false)
        status.suspectDamage(now: now)
        #expect(!status.isTidyUpDue(now: now))
    }

    @Test func onlyACleanCheckMovesOnToTheNextPart() throws {
        var status = Status()
        status.damage = "pack x is damaged"
        let disk = Destination.folder(try .init(volume: UUID(), path: ""))
        #expect(disk.checkPart(cleanChecks: status.cleanChecks) == "1/12")
        status.recordCleanCheck()
        #expect(status.damage == nil)
        #expect(disk.checkPart(cleanChecks: status.cleanChecks) == "2/12")
        #expect(Set((0..<12).map(disk.checkPart)).count == 12)
        let bucket = Destination.s3(
            try .init(endpoint: "https://example.com", bucket: "b", prefix: nil, region: "r"))
        #expect(Set((5..<261).map(bucket.checkPart)).count == 256)
        #expect(bucket.checkPart(cleanChecks: 256) == "1/256")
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
            status((100, .complete(vanished: []))).summary(now: now)
                == "The last backup was complete (4 days ago). A new one is overdue.")
        #expect(
            status((13 * 24, .complete(vanished: [])), (1, .incomplete(missed: [missed, missed])))
                .summary(now: now)
                    == """
                    The last backup is incomplete (1 hour ago): 2 files or folders were not backed \
                    up properly. \
                    Last complete backup: 13 days ago. A new one is overdue.
                    """)
        #expect(
            status((0, .incomplete(missed: []))).summary(now: now)
                == """
                The last backup is incomplete (just now): something may be missing. \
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
                Waiting for the backup disk to be connected. Last complete backup: 2 days ago.
                """)
        #expect(
            status((100, .complete(vanished: [])), (1, .waitingForDisk)).summary(now: now)
                == """
                Waiting for the backup disk to be connected. Last complete backup: 4 days ago. \
                A new one is overdue.
                """)
    }
}
