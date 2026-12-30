import BackfetchCore
import Foundation
import Testing

@testable import Backfetch

@MainActor
struct AppModelTests {
    private let backend = TestBackend()
    private let mac = TestMac()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func model(_ situation: Situation) async -> AppModel {
        await backend.set(situation)
        let model = AppModel(backend: backend, mac: mac, clock: { now })
        await model.refresh()
        return model
    }

    @Test(
        arguments: [
            .incomplete(missed: []), .incomplete(missed: [.init(path: "/a", reason: "b")]),
            .failed(reason: "c"),
        ] as [Status.Outcome])
    func aProblemIsNeverShownAsFine(outcome: Status.Outcome) async {
        let status = Status.after((now - 7200, .complete(vanished: [])), (now - 60, outcome))
        let idle = await model(.idle(status))
        #expect(idle.title == "Needs your attention")
        #expect(idle.dog == .needsAttention && idle.needsAttention)
        // While the next one runs, it is still there.
        let running = await model(.running(nil, status))
        #expect(running.needsAttention)
        #expect(running.text.contains("incomplete") || running.text.contains("failed"))
    }

    @Test func onlyACompleteBackupCountsAsBackedUp() async {
        let complete = await model(.idle(.after((now - 60, .complete(vanished: [])))))
        #expect(complete.title == "Backed up" && !complete.needsAttention)
        let waiting = await model(
            .idle(.after((now - 60, .complete(vanished: [])), (now, .waitingForDisk))))
        #expect(waiting.title == "Waiting for the backup disk")
        let first = await model(.idle(Status()))
        #expect(first.title == "Needs your attention")
    }

    @Test func nothingIsWrongWhileTheFirstBackupRuns() async {
        let model = await model(.running(nil, Status()))
        #expect(!model.needsAttention)
        #expect(model.text.contains("No backup yet."))
    }

    @Test func aStateThatCannotBeReadIsAProblemAndNotAMissingSetup() async {
        await backend.failToRead()
        let model = AppModel(backend: backend, mac: mac)
        await model.refresh()
        guard case .unreadable(let why) = model.one.state else {
            Issue.record("\(model.one.state)")
            return
        }
        #expect(why.details == "It did not work." && why.words.contains("cannot read"))
        #expect(model.needsAttention && model.canBackUp)
        #expect(mac.notices.map(\.text) == [model.text] && !model.text.contains("did not work"))
        // The technical reason is only for whoever is asked for help.
        model.copyMessage()
        #expect(mac.copied.last?.hasSuffix("It did not work.") == true)
    }

    /// Only a status that is damaged is replaced by the next backup.
    @Test func anotherReasonIsSaidAndNoBackupIsPromisedToSolveIt() async {
        await backend.failToRead(TestBackend.Failure(description: "No access."))
        let model = AppModel(backend: backend, mac: mac)
        await model.refresh()
        #expect(model.needsAttention && !model.canBackUp)
        #expect(
            model.text == "Backfetch cannot read how your last backups went. No access.")
        #expect(mac.notices.map(\.text) == [model.text])
        model.copyMessage()
        #expect(mac.copied.last == model.text)
    }

    @Test func damagedSettingsLeadToSetup() async {
        await backend.damageSettings()
        let model = AppModel(backend: backend, mac: mac)
        await model.repairJobs()
        #expect(model.needsSetup && model.needsAttention && !model.canBackUp)
        #expect(model.text == Explanation(DamagedSettings()).brief)
        // The only way to these sentences.
        #expect(model.moreAboutSharedProblem?.contains("recovery sheet") == true)
        #expect(mac.notices.count == 1)
        #expect(!model.quitText.contains("go on"))
    }

    @Test func aJobThatCannotBeRepairedIsAProblemUntilItIsSolved() async {
        await backend.set(jobProblem: TestBackend.Failure())
        let model = await model(.idle(.after((now, .complete(vanished: [])))))
        #expect(!model.needsAttention)
        await model.repairJobs()
        #expect(model.needsAttention && model.dog == .needsAttention)
        #expect(model.title == "Needs your attention")
        #expect(model.text.hasPrefix("It did not work. The last backup was complete"))
        #expect(mac.notices.map(\.text) == [model.text])
        // It does not go away by looking at it, and is told again only after a day.
        model.menuChanged(isOpen: false)
        await model.refresh()
        #expect(model.needsAttention && mac.notices.count == 1)
        await backend.set(jobProblem: nil)
        await model.backUpNow()
        #expect(model.one.jobProblem == nil)
    }

    @Test func turningOffAndOnAgainIsNoAlarm() async throws {
        await backend.set(try .madeUp(DemoData.destinations(1)))
        let old = (now - 9 * 86_400, Status.Outcome.complete(vanished: []))
        let model = await model(.running(nil, .after(old)))
        #expect(model.canTurnOff && !model.isTurnedOff)
        let told = mac.notices.count
        // The running backup was stopped with it.
        let stopped = Status.after(old, (now - 60, .stopped))
        await backend.set(.turnedOff(stopped))
        await model.turnOff()
        #expect(await backend.calls == [.turnOff])
        #expect(model.title == "Turned off" && model.dog == .asleep && !model.needsAttention)
        #expect(model.text.hasPrefix("No backups are being made"))
        #expect(!model.canBackUp && !model.canTurnOff && !model.needsSetup)
        #expect(!model.quitText.contains("go on"))

        await backend.set(.idle(stopped))
        await model.turnOn()
        #expect(await backend.calls == [.turnOff, .turnOn])
        #expect(!model.isTurnedOff && model.title == "Starting")
        await backend.set(.running(nil, stopped))
        await model.refresh()
        #expect(mac.notices.count == told)
        // Another problem is not kept back until then.
        await backend.failToRead()
        await model.refresh()
        #expect(mac.notices.count == told + 1)
        await backend.set(.running(nil, stopped))
        await model.refresh()
        // What comes of the new backup is news.
        await backend.set(.idle(.after(old, (now, .failed(reason: "The disk is broken.")))))
        await model.refresh()
        #expect(mac.notices.count == told + 2)
    }

    /// The hourly repair tries again, and until then it is not hidden.
    @Test func turningOffThatDoesNotWorkIsSaid() async throws {
        await backend.set(try .madeUp(DemoData.destinations(1)))
        let status = Status.after((now - 60, .complete(vanished: [])))
        let model = await model(.idle(status))
        await backend.set(isFailing: true)
        await model.turnOff()
        // Not even saved.
        #expect(model.problem == "It did not work." && !model.needsAttention)
        await backend.set(isFailing: false)
        await backend.set(jobProblem: TestBackend.Failure())
        await backend.set(.turnedOff(status))
        await model.turnOff()
        #expect(model.problem == nil && model.canCopy)
        #expect(model.needsAttention && model.dog == .needsAttention)
        #expect(mac.notices.map(\.text) == ["It did not work."])
        await backend.set(jobProblem: nil)
        await model.repairJobs()
        #expect(!model.needsAttention && model.title == "Turned off")
    }

    @Test func theMessageCanBeCopied() async {
        let model = await model(.idle(.after((now, .failed(reason: "The disk is broken.")))))
        model.copyMessage()
        #expect(mac.copied == [model.text] && model.hasCopied)
        #expect(mac.copied[0].contains("The disk is broken."))
        #expect(mac.secrets.isEmpty)
    }

    @Test func itLooksMoreOftenWhileSomethingHappens() async {
        let idle = await model(.idle(.after((now, .complete(vanished: [])))))
        #expect(idle.interval == .seconds(10))
        idle.menuChanged(isOpen: true)
        #expect(idle.interval == .seconds(2))
        idle.menuChanged(isOpen: false)
        #expect(idle.interval == .seconds(10))
        #expect(await model(.running(nil, Status())).interval == .seconds(2))
    }

    @Test func aBackupThatDoesNotStartIsReported() async {
        let status = Status.after((now - 60, .complete(vanished: [])))
        await backend.set(.idle(status))
        var time = now
        let model = AppModel(backend: backend, mac: mac, clock: { time })
        await model.refresh()
        await model.backUpNow()
        #expect(model.title == "Starting" && !model.canBackUp)
        time += 31
        await model.refresh()
        #expect(model.one.problem != nil && model.canBackUp)

        await model.backUpNow()
        #expect(model.one.problem == nil)
        await backend.set(.running(nil, status))
        await model.refresh()
        #expect(model.title == "Backing up" && model.one.problem == nil && model.one.canStop)
        await model.one.stop()
        #expect(model.title == "Stopping" && !model.one.canStop)
        #expect(!model.needsAttention)
        await backend.set(.idle(status))
        await model.refresh()
        #expect(model.title == "Backed up")
        #expect(await backend.calls == [.backUpNow, .backUpNow, .stop])
    }

    @Test func directlyAfterSetupThereIsNoAlarm() async {
        await backend.set(.idle(Status()))
        var time = now
        let model = AppModel(backend: backend, mac: mac, clock: { time })
        await model.setupFinished(jobProblem: nil)
        model.stopWatching()
        #expect(model.title == "Starting" && model.dog == .backingUp && !model.needsAttention)
        // But if it does not start, there is one.
        time += 31
        await model.refresh()
        #expect(model.one.problem != nil && model.needsAttention && model.dog == .needsAttention)
    }

    @Test func aBackupThatTheUserStopsIsNoAlarm() async {
        let complete = (now - 7200, Status.Outcome.complete(vanished: []))
        let failed = (now - 60, Status.Outcome.stopped)
        let model = await model(.running(nil, .after(complete)))
        await model.one.stop()
        await backend.set(.idle(.after(complete, failed)))
        await model.refresh()
        #expect(model.title == "Stopped" && !model.needsAttention && model.dog == .asleep)
        #expect(mac.notices.isEmpty && model.canBackUp)
        // The next one fails by itself.
        await backend.set(.idle(.after(complete, failed, (now, .failed(reason: "Broken.")))))
        await model.refresh()
        #expect(model.needsAttention && model.text.contains("Broken.") && mac.notices.count == 1)
    }

    @Test func stoppingHidesNoOtherProblem() async {
        var status = Status.after((now - 7200, .complete(vanished: [])))
        status.damage = "Data is gone."
        let model = await model(.running(nil, status))
        await model.one.stop()
        status.record(.init(start: now - 60, end: now, outcome: .stopped))
        await backend.set(.idle(status))
        await model.refresh()
        #expect(model.needsAttention && model.text.contains(Status.damageWarning))

        // Too old is a problem too.
        let old = (now - 200 * 3600, Status.Outcome.complete(vanished: []))
        let late = await self.model(.running(nil, .after(old)))
        await late.one.stop()
        await backend.set(.idle(.after(old, (now - 60, .stopped))))
        await late.refresh()
        #expect(late.needsAttention && late.title == "Needs your attention")
    }

    /// The silence after a stop is only about the stop. Without a new backup, it would never end.
    @Test(arguments: [nil, TestBackend.Failure()])
    func afterAStopItIsSaidThatNoBackupsStart(jobProblem: TestBackend.Failure?) async {
        var (time, uptime) = (now, 1000.0)
        let complete = (now - 7200, Status.Outcome.complete(vanished: []))
        await backend.set(.running(nil, .after(complete)))
        let model = AppModel(backend: backend, mac: mac, clock: { time }, uptime: { uptime })
        await model.refresh()
        await model.one.stop()
        await backend.set(.idle(.after(complete, (now - 60, .stopped))))
        await model.refresh()
        await backend.set(jobProblem: jobProblem)
        #expect(mac.notices.isEmpty && !model.needsAttention)
        var notices: [Int] = []
        for _ in 0..<72 {
            time += 3600
            uptime += 3600
            await model.repairJobs()
            notices.append(mac.notices.count)
        }
        #expect(model.needsAttention)
        // At once if the reason is known, else as soon as the silence is too long, and then once a day.
        #expect(notices[0] == (jobProblem == nil ? 0 : 1) && notices[3] == 1)
        #expect(notices[23] == 1 && notices.last == 3)
        let notice = mac.notices.first
        #expect(notice?.title == "Backfetch needs your attention")
        #expect(notice?.text.contains("starts the next one") == false)
        #expect(notice?.text.hasSuffix("The last backup was stopped.") == true)
    }

    /// Nor does it hide that the last complete backup gets too old. A stop during damage that is known is no news.
    @Test func afterAStopLastingProblemsAreSaid() async {
        var time = now
        let complete = (now - 7200, Status.Outcome.complete(vanished: []))
        await backend.set(.running(nil, .after(complete)))
        let model = AppModel(
            backend: backend, mac: mac, clock: { time }, uptime: { 1000 })
        await model.refresh()
        await model.one.stop()
        await backend.set(.idle(.after(complete, (now - 60, .stopped))))
        await model.refresh()
        time += 6 * 86_400
        await model.refresh()
        #expect(mac.notices.isEmpty)
        time += 86_400
        await model.refresh()
        #expect(mac.notices.count == 1)

        var damaged = Status.after((time - 60, .complete(vanished: [])))
        damaged.damage = "Data is gone."
        await backend.set(.running(nil, damaged))
        await model.refresh()
        #expect(mac.notices.count == 2)
        await model.one.stop()
        damaged.record(.init(start: time, end: time, outcome: .stopped))
        await backend.set(.idle(damaged))
        await model.refresh()
        #expect(mac.notices.count == 2)
    }

    /// It can fail for another reason just before the stop comes.
    @Test func stoppingHidesNoRealFailure() async {
        let complete = (now - 7200, Status.Outcome.complete(vanished: []))
        let model = await model(.running(nil, .after(complete)))
        await model.one.stop()
        await backend.set(
            .idle(.after(complete, (now - 60, .failed(reason: "The disk is broken.")))))
        await model.refresh()
        #expect(model.needsAttention && model.text.contains("The disk is broken."))
        #expect(mac.notices.count == 1)
    }

    /// Whoever stops it knows that there is none yet. It is still said.
    @Test func stoppingTheVeryFirstBackupIsNoAlarm() async {
        let model = await model(.running(nil, Status()))
        await model.one.stop()
        let stopped = Status.after((now - 60, .stopped))
        await backend.set(.idle(stopped))
        await model.refresh()
        #expect(model.title == "Stopped" && !model.needsAttention && model.dog == .asleep)
        #expect(model.text.contains("There is no complete backup yet."))
        #expect(mac.notices.isEmpty)
        // If the next one fails by itself, or the app no longer knows who stopped it, it is one.
        #expect(await self.model(.idle(stopped)).needsAttention)
    }

    /// If the disk of this Mac is full, the job can say nothing.
    @Test func aJobThatNoLongerRunsIsNoticed() async {
        let complete = Status.after((now - 60, .complete(vanished: [])))
        await backend.set(.idle(complete))
        var uptime: TimeInterval = 1000
        let model = AppModel(backend: backend, mac: mac, clock: { now }, uptime: { uptime })
        await model.refresh()
        uptime += 3 * 60 * 60
        await model.refresh()
        #expect(!model.needsAttention)
        uptime += 60
        await model.refresh()
        #expect(model.needsAttention && model.dog == .needsAttention && mac.notices.count == 1)
        #expect(model.text.hasPrefix("No backup has started for hours, and"))
        // Repairing the job is not enough.
        await model.repairJobs()
        #expect(model.needsAttention)
        // Any new attempt is a sign.
        await backend.set(.idle(.after((now, .complete(vanished: [])))))
        await model.refresh()
        #expect(!model.needsAttention)
        // A long backup is one too.
        await backend.set(.running(nil, complete))
        uptime += 100 * 60 * 60
        await model.refresh()
        await backend.set(.idle(complete))
        await model.refresh()
        #expect(!model.needsAttention)
    }

    /// The first backup to another destination can take days. That is no reason to think that macOS starts nothing, but it
    /// does not hide either that this one gets too old.
    @Test func whileItWaitsForItsTurnOnlyAnOldBackupIsAProblem() async {
        let complete = Status.after((now - 60, .complete(vanished: [])))
        await backend.set(.running(.init(phase: .waiting), complete))
        var uptime: TimeInterval = 1000
        var time = now
        let model = AppModel(backend: backend, mac: mac, clock: { time }, uptime: { uptime })
        for hour in 0...180 {
            await model.refresh()
            #expect(!model.text.contains("No backup has started"))
            #expect(
                model.title
                    == (model.needsAttention ? "Needs your attention" : "Waiting for its turn"))
            // A week.
            #expect(model.needsAttention == (hour >= 168))
            time += 60 * 60
            uptime += 60 * 60
        }
        #expect(mac.notices.count == 1)
        // Its turn has come.
        await backend.set(.running(.init(phase: .preparing), complete))
        await model.refresh()
        #expect(model.dog == .backingUp)
        // Or it was stopped: a silent job is only one after hours.
        await backend.set(.idle(Status.after((time - 60, .complete(vanished: [])))))
        await model.refresh()
        #expect(!model.needsAttention)
    }

    /// After failures the job runs less often. The notification still comes every day.
    @Test func aJobThatWaitsAfterFailuresIsNoSilentJob() async {
        var status = Status.after((now - 60, .complete(vanished: [])))
        var uptime: TimeInterval = 1000
        var time = now
        let model = AppModel(backend: backend, mac: mac, clock: { time }, uptime: { uptime })
        func wait(hours: Int) async {
            for _ in 0..<hours {
                time += 60 * 60
                uptime += 60 * 60
                await model.refresh()
            }
        }
        for hours in [1, 2] + Array(repeating: 4, count: 14) {
            status.record(.init(start: time, end: time, outcome: .failed(reason: "full")))
            await backend.set(.idle(status))
            await model.refresh()
            await wait(hours: hours)
            #expect(model.one.jobProblem == nil && model.needsAttention)
        }
        // Now, after one and after two days. The backup is not overdue yet.
        #expect(mac.notices.count == 3)
        await wait(hours: 3)
        #expect(model.one.jobProblem != nil)
    }

    @Test func aProblemThatCameUpWhileTheMenuWasClosedIsShownWhenItOpens() async {
        await backend.set(.idle(.after((now - 60, .complete(vanished: [])))))
        var time = now
        let model = AppModel(backend: backend, mac: mac, clock: { time })
        await model.refresh()
        model.menuChanged(isOpen: true)
        await model.backUpNow()
        model.menuChanged(isOpen: false)
        time += 31
        await model.refresh()
        model.menuChanged(isOpen: true)
        #expect(model.one.problem != nil)
        // Seen once is enough.
        model.menuChanged(isOpen: false)
        #expect(model.one.problem == nil)
    }

    @Test func aProblemIsNotifiedAsSoonAsNotificationsAreOn() async {
        mac.allowsNotifications = false
        let model = await model(.idle(.after((now, .failed(reason: "a")))))
        #expect(mac.notices.isEmpty && !model.mayNotify)
        mac.allowsNotifications = true
        await model.refresh()
        #expect(mac.notices.count == 1)
        await model.refresh()
        #expect(mac.notices.count == 1)
    }

    /// Nothing may be missing without a hint, and "Copy Message" always has all of it.
    @Test func whatTheMenuLeavesOutIsBehindShowDetails() async {
        let complete = Status.Outcome.complete(vanished: [])
        let short = Status.Outcome.failed(reason: "It broke. Fix it.")
        let long = Status.Outcome.failed(reason: "It broke. Fix it.\n\nOr do that.")
        for (outcome, hasButton) in [
            (complete, false), (short, false), (long, true),
            (.failed(reason: "It broke. Fix it.", details: "exit 1"), true),
        ] as [(Status.Outcome, Bool)] {
            let model = await model(.idle(.after((now, outcome))))
            #expect((model.one.detailsTitle == "Show Details…") == hasButton, "\(outcome)")
            #expect(!model.text.contains("Or do that."))
            #expect(mac.notices.allSatisfy { !$0.text.contains("Or do that.") })
            guard case .failed(let reason, let details) = outcome else { continue }
            model.copyMessage()
            let copied = mac.copied.last ?? ""
            #expect(copied.contains("Or do that.") == reason.contains("Or do that."))
            #expect(copied.contains("exit 1") == (details != nil))
            #expect(model.one.technicalDetails == details)
        }
        let gap = Status.Outcome.incomplete(missed: [.init(path: "/a", reason: "b")])
        let missing = await model(.idle(.after((now - 60, complete), (now, gap))))
        #expect(missing.one.detailsTitle == "Show Missed Files…")
        #expect(missing.one.missedFilesText.contains("Last complete backup: "))
    }

    /// The window for missed files also has to say what else is wrong.
    @Test func missedFilesDoNotHideThatOldBackupsStay() async {
        var status = Status.after(
            (now, .incomplete(missed: [.init(path: "/a", reason: "b")])))
        status.planTidyUp(now: now, problem: "It is full.\n\nMake room.", inDays: 1)
        let model = await model(.idle(status))
        #expect(model.text.contains("Old backups are also not being removed."))
        #expect(model.one.missedFilesText.contains("Make room."))
        // It stands in the window that this button opens.
        #expect(model.text.contains("“Show Missed Files…”"))
        #expect(!model.one.missedFilesText.contains("“Show Missed Files…”"))
    }

    @Test func aProblemOfBackfetchItselfKeepsItsRest() async {
        await backend.failToRead(TestBackend.Failure(description: "No.\n\nOr so."))
        let model = AppModel(backend: backend, mac: mac)
        await model.refresh()
        #expect(!model.text.contains("Or so."))
        #expect(model.one.detailsTitle == "Show Details…" && model.one.details.contains("Or so."))
    }

    @Test func withDamageNothingCountsAsBackedUp() async {
        let missed = Status.Outcome.incomplete(missed: [.init(path: "/a", reason: "b")])
        var status = Status.after((now, missed))
        // restic can also report a problem without naming a file.
        #expect(await !model(.idle(status)).one.missedFilesText.contains("Everything else"))
        status.damage = "Data is gone."
        let damaged = await model(.idle(status))
        #expect(damaged.one.missedFilesText.contains(Status.damageWarning))
        #expect(!damaged.one.missedFilesText.contains("Data is gone."))
        #expect(!damaged.one.missedFilesText.contains("“Show Missed Files…”"))
        // The menu only has the most important, and what is copied has everything.
        #expect(damaged.one.isDamaged && damaged.needsAttention)
        #expect(damaged.text == "\(Status.damageWarning) There is no complete backup yet.")
        damaged.copyMessage()
        #expect(mac.copied.last?.contains("Data is gone.") == true)
    }

    /// The menu has no room for them, but whoever helps needs them.
    @Test func theWordsOfResticAreOnlyInTheCopiedMessage() async {
        let why = Explanation(restic: "dial tcp: odd", exitCode: 1)
        let failed = Status.Outcome.failed(reason: why.words, details: why.details)
        let model = await model(.idle(.after((now, failed))))
        #expect(model.text.contains(why.words) && !model.text.contains("odd"))
        model.copyMessage()
        #expect(mac.copied.last?.contains(why.words) == true)
        #expect(mac.copied.last?.contains("Details: dial tcp: odd") == true)
    }

    @Test func quittingPromisesNoBackupsBeforeSetup() async {
        let new = await model(.notSetUp)
        #expect(!new.quitText.contains("go on") && !new.quitText.contains("restore"))
        let model = await model(.idle(Status()))
        #expect(model.quitText.contains("nobody warns you"))
        #expect(!model.quitText.contains("restore"))
    }

    /// After quitting, nobody warns any more, so this is the last chance to say it.
    @Test func quittingDoesNotPromiseBackupsThatMayNotStart() async {
        await backend.set(jobProblem: TestBackend.Failure())
        let blocked = await model(.idle(.after((now, .complete(vanished: [])))))
        await blocked.repairJobs()
        #expect(blocked.needsAttention)
        #expect(!blocked.quitText.contains("go on"))
        #expect(blocked.quitText.contains("may not start"))
        #expect(blocked.quitText.contains("nobody warns you"))

        await backend.set(jobProblem: nil)
        await blocked.repairJobs()
        #expect(blocked.quitText.contains("go on"))
        await backend.set(sharedProblem: TestBackend.Failure())
        await blocked.repairJobs()
        #expect(blocked.quitText.contains("may not start"))
    }

    @Test func notSetUpYetIsNoAlarm() async {
        let model = await model(.notSetUp)
        #expect(model.title == "Not set up yet" && model.needsSetup)
        #expect(!model.needsAttention && model.dog == .asleep && mac.notices.isEmpty)
    }

    @Test func aRestoreOutlivesItsWindowAndIsThenForgotten() async throws {
        let model = await model(.notSetUp)
        #expect(!model.canOpenRestore)
        let place = URL(filePath: "/Users/anna/Desktop", directoryHint: .isDirectory)
        model.restore.open(DemoBackups(delay: .milliseconds(100)))
        let restore = try #require(model.restore.model)
        await restore.load()
        let work = Task {
            await restore.restore(["/a"], from: try #require(restore.snapshot), into: place)
        }
        while !restore.isRunning { await Task.yield() }
        model.restore.close()
        model.restore.open(backend)
        #expect(model.restore.model === restore && model.canOpenRestore)
        #expect(model.quitText.contains("restore is still running"))
        try await work.value
        #expect(model.canOpenRestore)
        // Now the result was on the screen, and the key of the other backups must go.
        model.restore.close()
        #expect(model.restore.model == nil && !model.canOpenRestore)
    }

    @Test func showsPathsAsPeopleKnowThem() async {
        let iCloud = "\(mac.home)/Library/Mobile Documents/com~apple~CloudDocs"
        let model = await model(
            .idle(.after((now, .incomplete(missed: [.init(path: "\(iCloud)/a", reason: "b")])))))
        #expect(model.text.contains("“iCloud Drive/a”"))
        #expect(mac.notices.map(\.text) == [model.text])
    }

    @Test func aRequestThatFailsIsReported() async {
        let model = await model(.idle(.after((now, .complete(vanished: [])))))
        await backend.set(isFailing: true)
        await model.backUpNow()
        #expect(model.one.problem == "It did not work." && model.title == "Backed up")
    }

    @Test func theLogIsOpenedOrTheReasonIsShown() async {
        let model = await model(.idle(.after((now, .complete(vanished: [])))))
        await model.showLog()
        #expect(mac.openedDocuments.map(\.path) == ["/log.txt"] && model.problem == nil)
        await backend.set(isFailing: true)
        await model.showLog()
        #expect(mac.openedDocuments.count == 1 && model.problem == "It did not work.")
    }

    @Test func theWordsOfMacOSAreOnlyDetails() {
        #expect(mac.explain(DestinationNotConnected()).words == "\(DestinationNotConnected())")
        let error = CocoaError(.fileNoSuchFile)
        for error in [error as any Error, error as NSError] {
            #expect(mac.explain(error).words == Explanation.unknownOnThisMac)
            #expect(mac.explain(error).details == error.localizedDescription)
        }
    }
}
