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
        #expect(model.text.contains("Your first backup is not complete yet."))
    }

    @Test func aStateThatCannotBeReadIsAProblemAndNotAMissingSetup() async {
        await backend.failToRead()
        let model = AppModel(backend: backend, mac: mac)
        await model.refresh()
        #expect(model.state == .unreadable("It did not work."))
        #expect(model.needsAttention && !model.canBackUp)
        #expect(mac.notices.count == 1)
    }

    @Test func damagedSettingsLeadToSetup() async {
        await backend.damageSettings()
        let model = AppModel(backend: backend, mac: mac)
        await model.repairJob()
        #expect(model.needsSetup && model.needsAttention && !model.canBackUp)
        #expect(model.text == DamagedSettings().description)
        #expect(mac.notices.count == 1)
        #expect(!model.quitText(isRestoring: false).contains("go on"))
    }

    @Test func aJobThatCannotBeRepairedIsAProblemUntilItIsSolved() async {
        await backend.set(jobProblem: TestBackend.Failure())
        let model = await model(.idle(.after((now, .complete(vanished: [])))))
        #expect(!model.needsAttention)
        await model.repairJob()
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
        #expect(model.jobProblem == nil)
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
        #expect(model.problem != nil && model.canBackUp)

        await model.backUpNow()
        #expect(model.problem == nil)
        await backend.set(.running(nil, status))
        await model.refresh()
        #expect(model.title == "Backing up" && model.problem == nil && model.canStop)
        await model.stop()
        #expect(model.title == "Stopping" && !model.canStop)
        await backend.set(.idle(status))
        await model.refresh()
        #expect(model.title == "Backed up")
        #expect(await backend.calls == [.backUpNow, .backUpNow, .stop])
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
        #expect(model.problem != nil)
        // Seen once is enough.
        model.menuChanged(isOpen: false)
        #expect(model.problem == nil)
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

    @Test func withDamageNothingCountsAsBackedUp() async {
        let missed = Status.Outcome.incomplete(missed: [.init(path: "/a", reason: "b")])
        var status = Status.after((now, missed))
        #expect(
            await model(.idle(status)).missedFilesText.contains("Everything else is backed up."))
        status.damage = "Data is gone."
        let damaged = await model(.idle(status))
        #expect(!damaged.missedFilesText.contains("Everything else is backed up."))
        #expect(damaged.missedFilesText.contains("Data is gone."))
    }

    @Test func quittingPromisesNoBackupsBeforeSetup() async {
        #expect(!(await model(.notSetUp).quitText(isRestoring: false).contains("go on")))
        let model = await model(.idle(Status()))
        #expect(model.quitText(isRestoring: false).contains("nobody warns you"))
        #expect(!model.quitText(isRestoring: false).contains("restore"))
        #expect(model.quitText(isRestoring: true).contains("restore"))
    }

    @Test func aRequestThatFailsIsReported() async {
        let model = await model(.idle(.after((now, .complete(vanished: [])))))
        await backend.set(isFailing: true)
        await model.backUpNow()
        #expect(model.problem == "It did not work." && model.title == "Backed up")
    }

    @Test func errorsOfMacOSAreShownInItsWords() {
        #expect(words(for: DestinationNotConnected()) == DestinationNotConnected().description)
        let error = CocoaError(.fileNoSuchFile)
        #expect(words(for: error) == error.localizedDescription)
        #expect(words(for: error as NSError) == error.localizedDescription)
    }
}
