import Foundation
import Testing

@testable import BackfetchCore

struct SituationTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let missed = MissedItem(path: "/Users/example/a", reason: "no")

    private func status(_ attempts: (hoursAgo: Double, outcome: Status.Outcome)...) -> Status {
        var status = Status()
        for attempt in attempts {
            let start = now.addingTimeInterval(-attempt.hoursAgo * 3600)
            status.record(.init(start: start, end: start + 60, outcome: attempt.outcome))
        }
        return status
    }

    @Test func theDogOnlySleepsWhenAllIsBackedUp() {
        let complete = Status.Outcome.complete(vanished: [])
        let gap = Status.Outcome.incomplete(missed: [missed])
        var damaged = status((1, complete))
        damaged.damage = "pack x"
        var full = status((1, complete))
        full.tidyUpProblem = "no space"
        for (status, dog) in [
            (status((1, complete)), .asleep), (status((5, gap), (1, complete)), .asleep),
            // Waiting is not a problem yet.
            (status((5, complete), (1, .waitingForDisk)), .asleep),
            (status((80, complete), (1, .waitingForDisk)), .needsAttention),
            (status((80, complete)), .needsAttention), (Status(), .needsAttention),
            (status((1, .waitingForDisk)), .needsAttention),
            (status((5, complete), (1, gap)), .needsAttention),
            (status((5, complete), (1, .failed(reason: "no"))), .needsAttention),
            (damaged, .needsAttention), (full, .needsAttention),
        ] as [(Status, Situation.Dog)] {
            #expect(Situation.idle(status).dog(now: now) == dog, "\(status)")
        }
        #expect(Situation.notSetUp.dog(now: now) == .asleep)
    }

    @Test(
        arguments: [
            (nil, .backingUp), (.preparing, .backingUp), (.backingUp, .backingUp),
            (.checking, .checking), (.makingRoom, .checking),
        ] as [(BackupProgress.Phase?, Situation.Dog)])
    func theDogShowsWhatIsRunning(phase: BackupProgress.Phase?, dog: Situation.Dog) {
        let situation = Situation.running(phase.map { .init(phase: $0) }, Status())
        #expect(situation.dog(now: now) == dog)
    }

    @Test func saysHowFarItIs() {
        let counters = BackupMessage.Progress(
            filesDone: 0, totalFiles: 5000, bytesDone: 0, totalBytes: 3_200_000_000,
            currentFiles: [])
        let done = status((1, .complete(vanished: [])))
        #expect(
            Situation.running(.init(phase: .backingUp, counters: counters), done).words(now: now)
                == "0 of 5,000 files, 0 bytes of 3.2 GB.")
        #expect(Situation.running(nil, done).words(now: now) == "This can take a while.")
        #expect(
            Situation.running(.init(phase: .checking), done).words(now: now)
                == "Checking the stored backups for damage.")
    }

    @Test func aRunningBackupDoesNotHideAProblem() {
        let failed = status((5, .complete(vanished: [])), (1, .failed(reason: "no")))
        #expect(
            Situation.running(.init(phase: .preparing), failed).words(now: now)
                == "Getting ready to back up. " + failed.summary(now: now))
        #expect(
            Situation.running(.init(phase: .preparing), Status()).words(now: now)
                == "Getting ready to back up. Your first backup is not complete yet.")
    }

    @Test func namesWhatIsInTheWayOfTheFirstBackup() {
        let first = "Your first backup is not complete yet."
        let four = (1...4).map { MissedItem(path: "/\($0)", reason: "no") }
        for (outcome, words) in [
            (.incomplete(missed: [missed]), " Not backed up properly: “/Users/example/a”."),
            (.incomplete(missed: four), " Not backed up properly: “/1”, “/2”, “/3” and 1 more."),
            (.incomplete(missed: []), " Something may be missing from it."),
            (.failed(reason: "wrong\npassword"), " The last try failed: wrong password."),
            (.waitingForDisk, " Connect the backup disk to go on."),
        ] as [(Status.Outcome, String)] {
            #expect(Situation.idle(status((1, outcome))).words(now: now) == first + words)
        }
        #expect(Situation.idle(Status()).words(now: now) == first)

        var status = status((1, .incomplete(missed: [])))
        status.damage = "pack x"
        status.tidyUpProblem = "no space"
        status.recordCutShort(start: now)
        #expect(
            Situation.idle(status).details(now: now)
                == Self.damageDetails + first
                + " Something may be missing from it. An earlier try was cut short."
                + " Old backups are not being removed: no space.")
    }

    @Test func afterTheFirstCompleteBackupItUsesTheSummary() {
        let status = status((5, .complete(vanished: [])), (1, .incomplete(missed: [missed])))
        #expect(Situation.idle(status).words(now: now) == status.summary(now: now))
        #expect(Situation.idle(status).details(now: now) == status.summary(now: now))
    }

    @Test func damageIsSaidInShortAndEverythingElseInTheDetails() {
        var status = status((5, .complete(vanished: [])), (1, .incomplete(missed: [missed])))
        status.damage = "pack x"
        let short = Self.damage
        #expect(Situation.idle(status).words(now: now) == short)
        #expect(
            Situation.running(.init(phase: .preparing), status).words(now: now)
                == "Getting ready to back up. " + short)
        var others = status
        others.damage = nil
        #expect(
            Situation.idle(status).details(now: now)
                == Self.damageDetails + others.summary(now: now))
    }

    private static let damage =
        "Your backups are damaged. Some files may not be restorable. Old backups are being kept."
    private static let damageDetails =
        damage + " You can choose another place for new backups in Settings. "

    /// Damage alone would sound as if new backups were still being made.
    @Test func damageDoesNotHideThatThereAreNoNewBackups() {
        for (outcome, words) in [
            (.failed(reason: "no"), " New backups are failing too."),
            (.waitingForDisk, " Connect the backup disk to go on."),
            (.incomplete(missed: []), ""),
        ] as [(Status.Outcome, String)] {
            var status = status((5, .complete(vanished: [])), (1, outcome))
            status.damage = "pack x"
            #expect(Situation.idle(status).words(now: now) == Self.damage + words)
        }
    }

    @Test func aBackupThatTheUserHasStoppedIsNoAlarm() {
        let stopped = Situation.stopped(status((5, .complete(vanished: []))))
        #expect(stopped.dog(now: now) == .asleep && stopped.title(now: now) == "Stopped")
        #expect(stopped.words(now: now).hasPrefix("You stopped the last backup."))
    }

    @Test func theTitleSaysItInAFewWords() {
        let done = status((1, .complete(vanished: [])))
        for (situation, title) in [
            (.notSetUp, "Not set up yet"), (.idle(done), "Backed up"),
            (
                .idle(status((5, .complete(vanished: [])), (1, .waitingForDisk))),
                "Waiting for the backup disk"
            ),
            (.idle(Status()), "Needs your attention"), (.running(nil, done), "Backing up"),
            (.running(.init(phase: .makingRoom), done), "Checking and tidying up"),
        ] as [(Situation, String)] {
            #expect(situation.title(now: now) == title)
        }
    }
}
