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
        full.planTidyUp(now: now, problem: "no space", inDays: 1)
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
                == "Getting ready to back up. No backup yet.")
    }

    /// Also before the first complete backup.
    @Test func withoutDamageItIsTheSummary() {
        for status in [
            Status(), status((1, .incomplete(missed: [missed]))), status((1, .waitingForDisk)),
            status((5, .complete(vanished: [])), (1, .incomplete(missed: [missed]))),
        ] {
            #expect(Situation.idle(status).words(now: now) == status.summary(now: now))
            #expect(Situation.idle(status).details(now: now) == status.summary(now: now))
        }
    }

    @Test func damageIsSaidInShortAndEverythingElseInTheDetails() {
        var status = status((5, .complete(vanished: [])), (1, .incomplete(missed: [missed])))
        status.damage = "pack x"
        let short =
            "Your backups are damaged. Some files may not be restorable. Old backups are being kept."
        #expect(Situation.idle(status).words(now: now) == short)
        #expect(
            Situation.running(.init(phase: .preparing), status).words(now: now)
                == "Getting ready to back up. " + short)
        #expect(Situation.idle(status).details(now: now) == status.summary(now: now))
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
