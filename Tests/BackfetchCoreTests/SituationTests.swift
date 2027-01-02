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
            (status((100, complete), (1, .waitingForDisk)), .asleep),
            (status((200, complete), (1, .waitingForDisk)), .needsAttention),
            (status((200, complete)), .needsAttention), (Status(), .needsAttention),
            (status((1, .waitingForDisk)), .needsAttention),
            (status((5, complete), (1, gap)), .needsAttention),
            (status((5, complete), (1, .failed(reason: "no"))), .needsAttention),
            (damaged, .needsAttention), (full, .needsAttention),
        ] as [(Status, Situation.Dog)] {
            #expect(Situation.idle(status).dog(now: now) == dog, "\(status)")
        }
        #expect(Situation.notSetUp.dog(now: now) == .asleep)
    }

    /// Until it has done so for a week. Also before the first complete backup, which a disk has to be there for.
    @Test func waitingForWiFiIsNoAlarm() {
        let complete = Status.Outcome.complete(vanished: [])
        for (status, isAlarm) in [
            (status((100, complete), (1, .waitingForWiFi)), false),
            (status((100, complete), (5, .stopped), (1, .waitingForWiFi)), false),
            (status((5, .stopped), (1, .waitingForWiFi)), false),
            (status((169, complete), (1, .waitingForWiFi)), true),
            (status((1, .waitingForWiFi)).shown(addedOn: now - 6 * 86_400, now: now), false),
            (status((1, .waitingForWiFi)).shown(addedOn: now - 8 * 86_400, now: now), true),
        ] {
            let situation = Situation.idle(status)
            #expect(situation.dog(now: now) == (isAlarm ? .needsAttention : .asleep), "\(status)")
            #expect(
                situation.title(now: now)
                    == (isAlarm ? "Needs your attention" : "Waiting for Wi-Fi"))
            #expect(situation.words(now: now).hasPrefix(Status.waitingForWiFi))
            #expect(situation.words(now: now).contains("overdue") == isAlarm)
            #expect(status.isCompleteBackupTooOld(now: now) == isAlarm)
            // The next one has started.
            let words = Situation.running(.init(phase: .preparing), status).words(now: now)
            #expect(!words.contains("hotspot") && words.contains("overdue") == isAlarm)
        }
        // Damage is never hidden.
        var damaged = status((5, complete), (1, .waitingForWiFi))
        damaged.damage = "pack x"
        #expect(Situation.idle(damaged).dog(now: now) == .needsAttention)
        #expect(Situation.idle(damaged).words(now: now).hasPrefix(Status.damageWarning))
    }

    /// Wi-Fi does not solve it, and the user may have to do something about it.
    @Test func waitingForWiFiHidesNoProblem() {
        let complete = Status.Outcome.complete(vanished: [])
        let failed = Status.Outcome.failed(reason: "Bad key. Enter it again.\n\nOr so.")
        let gap = Status.Outcome.incomplete(missed: [missed])
        let next = "The next backup waits for Wi-Fi."
        for (before, title, words) in [
            (
                status((9, complete), (5, failed)), "The last backup failed",
                "The last backup failed (5 hours ago): Bad key. Enter it again. \(next)"
            ),
            (
                status((5, failed)), "The last backup failed",
                "The last backup failed (5 hours ago): Bad key. Enter it again. \(next) There is no complete backup yet."
            ),
            (
                status((9, complete), (5, gap)), "The last backup is incomplete",
                "The last backup is incomplete (5 hours ago). Not backed up properly: “/Users/example/a”. “Show Missed "
                    + "Files…” in the Backfetch menu says why, and what you can do. \(next)"
            ),
        ] {
            var status = before
            // However often it waits.
            for hoursAgo in [2.0, 1] {
                let time = now - hoursAgo * 3600
                status.record(.init(start: time, end: time, outcome: .waitingForWiFi))
            }
            let situation = Situation.idle(status)
            #expect(situation.dog(now: now) == .needsAttention)
            #expect(situation.title(now: now) == "Needs your attention")
            #expect(status.problemTitle(now: now) == title)
            #expect(situation.words(now: now) == words)
            // The most important problem first, and none of it is lost.
            #expect(situation.details(now: now).contains(Status.waitingForWiFi))
            #expect(situation.details(now: now).hasPrefix("The last backup"))
            let running = Situation.running(.init(phase: .preparing), status)
            #expect(
                running.words(now: now) == "Getting ready to back up. \(before.brief(now: now))")
            #expect(!running.details(now: now).contains("hotspot"))

            status.record(.init(start: now, end: now, outcome: complete))
            #expect(!status.needsAttention(now: now))
            status.record(.init(start: now, end: now, outcome: .waitingForWiFi))
            #expect(!status.needsAttention(now: now))
        }
    }

    @Test func turnedOffIsSaidPlainlyAndIsNoAlarm() {
        let failed = status((200, .complete(vanished: [])), (1, .failed(reason: "no")))
        let off = Situation.turnedOff(failed)
        #expect(off.dog(now: now) == .asleep && off.title(now: now) == "Turned off")
        #expect(
            off.words(now: now)
                == "No backups are being made, because you turned Backfetch off. Your stored backups stay "
                + "where they are. Last complete backup: 8 days ago.")
        #expect(!off.isDamaged)
        // Damage is still said.
        var damaged = failed
        damaged.damage = "pack x"
        #expect(Situation.turnedOff(damaged).isDamaged)
        #expect(Situation.turnedOff(damaged).words(now: now).contains(Status.damageWarning))
        #expect(Situation.turnedOff(Status()).words(now: now).contains("no complete backup"))
        // Not known is not the same as none.
        let unknown = Situation.turnedOff(nil).words(now: now)
        #expect(unknown.contains("cannot read") && !unknown.contains("no complete backup"))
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

    /// It can take days, for example behind a long first backup to another destination.
    @Test func whileItWaitsForItsTurnOnlyRealProblemsAreProblems() {
        func waiting(_ before: Status) -> Situation { .running(.init(phase: .waiting), before) }
        let complete = Status.Outcome.complete(vanished: [])
        let fine = waiting(status((5, complete)))
        #expect(fine.isWaiting && fine.dog(now: now) == .asleep)
        #expect(fine.title(now: now) == "Waiting for its turn")
        #expect(
            fine.words(now: now)
                == "Another backup is running. This one starts by itself when that has ended.")
        // Before the first one, nothing has gone wrong yet.
        #expect(waiting(Status()).dog(now: now) == .asleep)
        for before in [status((200, complete)), status((5, complete), (1, .failed(reason: "no")))] {
            #expect(waiting(before).dog(now: now) == .needsAttention)
            #expect(waiting(before).words(now: now).hasSuffix(before.brief(now: now)))
            #expect(waiting(before).details(now: now).hasSuffix(before.summary(now: now)))
        }
        #expect(waiting(status((200, complete))).words(now: now).contains("overdue"))
        #expect(!Situation.running(nil, Status()).isWaiting && !Situation.idle(Status()).isWaiting)
    }

    /// For example because another destination hangs. The first backup itself may take days.
    @Test func aFirstBackupThatWaitsForDaysIsAProblem() {
        for (days, isOverdue) in [(0.0, false), (6.9, false), (7.1, true), (14, true)] {
            let status = Status().shown(addedOn: now - days * 86_400, now: now)
            let waiting = Situation.running(.init(phase: .waiting), status)
            #expect(waiting.needsAttention(now: now) == isOverdue, "\(days)")
            #expect(waiting.dog(now: now) == (isOverdue ? .needsAttention : .asleep))
            #expect(waiting.words(now: now).contains("The first one is overdue.") == isOverdue)
            for phase in [BackupProgress.Phase.preparing, .backingUp] {
                let running = Situation.running(.init(phase: phase), status)
                #expect(!running.needsAttention(now: now) && running.dog(now: now) == .backingUp)
            }
        }
        // After the first one, its own date counts.
        let tried = status((1, .complete(vanished: [])))
        #expect(tried.shown(addedOn: now - 30 * 86_400, now: now) == tried)
    }

    /// Only a disk that is connected waits for its turn.
    @Test(arguments: [BackupProgress.Phase.waiting, .preparing, .backingUp])
    func whatHasFoundItsDiskDoesNotAskForIt(phase: BackupProgress.Phase) {
        let complete = Status.Outcome.complete(vanished: [])
        var damaged = status((200, complete), (1, .waitingForDisk))
        damaged.damage = "pack x"
        for before in [
            status((200, complete), (1, .waitingForDisk)), status((1, .waitingForDisk)),
            status((200, complete), (5, .failed(reason: "Broken.")), (1, .waitingForDisk)), damaged,
        ] {
            let running = Situation.running(.init(phase: phase), before)
            #expect(!running.words(now: now).contains("Connect the backup disk"))
            #expect(!running.details(now: now).contains("Connect the backup disk"))
            #expect(Situation.idle(before).words(now: now).contains("Connect the backup disk"))
            #expect(
                running.details(now: now).contains("Last complete backup: 8 days ago.")
                    == (before.lastComplete != nil))
            #expect(
                running.details(now: now).contains("Broken.")
                    == before.summary(now: now).contains("Broken."))
        }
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
                == "Getting ready to back up. The last backup failed (1 hour ago): no.")
        #expect(
            Situation.running(.init(phase: .preparing), failed).details(now: now)
                == "Getting ready to back up. " + failed.summary(now: now))
        #expect(
            Situation.running(.init(phase: .preparing), Status()).words(now: now)
                == "Getting ready to back up. No backup yet.")
    }

    /// Also before the first complete backup.
    @Test func withoutDamageItIsTheSummary() {
        for status in [
            Status(), status((1, .incomplete(missed: [missed]))), status((1, .waitingForDisk)),
            status((50, .complete(vanished: [])), (1, .incomplete(missed: [missed]))),
        ] {
            #expect(Situation.idle(status).words(now: now) == status.summary(now: now))
            #expect(Situation.idle(status).details(now: now) == status.summary(now: now))
        }
    }

    @Test func damageIsSaidInShortAndEverythingElseInTheDetails() {
        var status = status((5, .complete(vanished: [])), (1, .incomplete(missed: [missed])))
        status.damage = "pack x"
        let short = Self.damage
        let words = short + " The last backup is incomplete too."
        #expect(Situation.idle(status).words(now: now) == words)
        #expect(
            Situation.running(.init(phase: .preparing), status).words(now: now)
                == "Getting ready to back up. " + words)
        var others = status
        others.damage = nil
        #expect(
            Situation.idle(status).details(now: now)
                == Self.damageDetails + others.summary(now: now))
    }

    private static let damage =
        """
        The last check found damage in your stored backups, so some files may not be restorable from them. The files \
        on this Mac are not affected. If this is your only backup location, add another one in Settings.
        """
    private static let damageDetails = damage + " Old backups are being kept. "

    /// What happened, whether the backups are safe, and what to do now. The rest is one click away.
    @Test func theMenuSaysOnlyWhatIsImportant() {
        let complete = Status.Outcome.complete(vanished: [])
        let failed = Status.Outcome.failed(reason: "It broke. Fix it.\n\nOr do that.")
        let gap = Status.Outcome.incomplete(missed: [missed])
        for (status, words) in [
            (
                status((5, complete), (1, failed)),
                "The last backup failed (1 hour ago): It broke. Fix it."
            ),
            // An old backup is important, and that a new one is overdue says the same again.
            (
                status((240, complete), (1, failed)),
                "The last backup failed (1 hour ago): It broke. Fix it. Last complete backup: 10 days ago."
            ),
            (
                status((1, failed)),
                "The last backup failed (1 hour ago): It broke. Fix it. There is no complete backup yet."
            ),
            // Why it failed no longer matters before the disk is back.
            (
                status((50, complete), (5, failed), (1, .waitingForDisk)),
                "Connect the backup disk to go on. The next backup then starts by itself. The last backup failed "
                    + "(5 hours ago). Last complete backup: 2 days ago."
            ),
        ] as [(Status, String)] {
            #expect(status.brief(now: now) == words)
            #expect(status.summary(now: now).contains("Or do that."))
        }
        for (outcome, words) in [
            (
                complete,
                "Old backups are not being removed: It is full. Make room. The last backup was complete (1 hour ago)."
            ),
            (
                failed,
                "The last backup failed (1 hour ago): It broke. Fix it. Old backups are also not being removed."
            ),
        ] {
            var status = status((5, complete), (1, outcome))
            status.planTidyUp(now: now, problem: "It is full. Make room.\n\nOr wait.", inDays: 1)
            #expect(status.brief(now: now) == words)
            #expect(status.summary(now: now).contains("Or wait."))
        }
        // The same reason is enough once.
        var full = status((5, complete), (1, failed))
        full.planTidyUp(now: now, problem: "It broke. Fix it.\n\nOr do that.", inDays: 0)
        #expect(full.brief(now: now) == "The last backup failed (1 hour ago): It broke. Fix it.")
        #expect(!status((5, complete), (1, gap)).brief(now: now).contains("Last complete backup"))
        #expect(status((50, complete), (1, gap)).brief(now: now).hasSuffix("backup: 2 days ago."))
    }

    /// Nor if the last one is weeks old, or if there is none.
    @Test func damageDoesNotHideThatTheLastCompleteBackupIsOld() {
        let complete = Status.Outcome.complete(vanished: [])
        let gap = Status.Outcome.incomplete(missed: [missed])
        let failed = Status.Outcome.failed(reason: "no")
        let old = " Last complete backup: 29 days ago."
        for (before, words) in [
            (status((700, complete), (1, .waitingForWiFi)), old),
            (status((700, complete), (1, gap)), old),
            (status((700, complete), (1, failed)), " New backups are failing too." + old),
            (
                status((700, complete), (5, failed), (1, .waitingForWiFi)),
                " New backups are failing too." + old
            ),
            (status((700, complete)), old), (status((5, complete)), ""),
            (status((1, gap)), " There is no complete backup yet."),
            (status((5, complete), (1, .waitingForWiFi)), ""),
        ] {
            var status = before
            status.damage = "pack x"
            #expect(Situation.idle(status).words(now: now) == Self.damage + words)
        }
    }

    /// Damage alone would sound as if new backups were still being made.
    @Test func damageDoesNotHideThatThereAreNoNewBackups() {
        for (outcome, words) in [
            (.failed(reason: "no"), " New backups are failing too: no."),
            (.waitingForDisk, " Connect the backup disk to go on."),
            (.incomplete(missed: []), ""),
            // Nothing may contradict the warning, and stopping is no failure.
            (.stopped, ""),
            (
                .failed(reason: Explanation(restic: "killed", exitCode: 1).words),
                " New backups are failing too: Something went wrong while Backfetch worked with this backup location, "
                    + "and it does not know why. Check that the location is connected and has free space, and try "
                    + "again. If that does not help, ask for help and include the details."
            ),
            (
                .failed(reason: KnownCause.damagedData.words),
                " New backups are failing too: Backfetch cannot read a part of the stored ones."
            ),
            (
                .failed(reason: FullDisk.backupDisk.explanation),
                " New backups are failing too: \(FullDisk.explanationWithDamage)"
            ),
        ] as [(Status.Outcome, String)] {
            var status = status((5, .complete(vanished: [])), (1, outcome))
            status.damage = "pack x"
            let full = words.replacing(
                "New backups are failing too:", with: "The last backup failed (1 hour ago):")
            #expect(
                Situation.idle(status).details(now: now).hasPrefix(
                    Self.damage + " Old backups are being kept." + full))
            // The reason is only in the details.
            var short = words
            if case .failed = outcome { short = " New backups are failing too." }
            #expect(Situation.idle(status).words(now: now) == Self.damage + short)
        }
        for cause in KnownCause.allCases {
            for outcomes in [
                [(1, .failed(reason: cause.words))],
                [(2, .failed(reason: cause.words)), (1, .waitingForDisk)],
            ] as [[(Double, Status.Outcome)]] {
                var status = Status()
                for (hours, outcome) in outcomes {
                    let time = now - hours * 3600
                    status.record(.init(start: time, end: time, outcome: outcome))
                }
                status.damage = "pack x"
                for text in [
                    Situation.idle(status).words(now: now),
                    Situation.idle(status).details(now: now),
                ] { #expect(!text.contains(Explanation.noHarm)) }
            }
        }
    }

    @Test func aBackupThatTheUserHasStoppedIsNoAlarm() {
        let stopped = Situation.stopped(status((5, .complete(vanished: []))))
        #expect(stopped.dog(now: now) == .asleep && stopped.title(now: now) == "Stopped")
        #expect(stopped.words(now: now).hasPrefix("You stopped the last backup."))
        // The menu stays short here too.
        for (isFailing, more) in [(true, " Old backups are also not being removed."), (false, "")] {
            var status = status((5, .complete(vanished: [])))
            if isFailing {
                status.planTidyUp(now: now, problem: "It is full.\n\nMake room.", inDays: 1)
            } else {
                status.recordStoppedTidyUp(now: now)
            }
            let stopped = Situation.stopped(status)
            let words = "You stopped the last backup. Backfetch starts the next one by itself."
            #expect(stopped.words(now: now) == words + more)
            #expect(
                stopped.details(now: now).hasPrefix(words + " Old backups are not being removed: "))
        }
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
