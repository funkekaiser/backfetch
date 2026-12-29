import BackfetchCore
import Foundation
import Testing

@testable import Backfetch

@MainActor
struct SheetQuestionTests {
    private let backend = TestBackend()
    private let mac = TestMac()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let year: TimeInterval = 365 * 24 * 60 * 60

    /// The app after a start, at this time.
    private func open(at time: Date, _ outcome: Status.Outcome = .complete(vanished: [])) async
        -> AppModel
    {
        await backend.set(.idle(.after((time - 60, outcome))))
        let model = AppModel(backend: backend, mac: mac, clock: { time })
        await look(model)
        return model
    }

    private func look(_ model: AppModel) async {
        await model.refresh()
        await model.lookAtSheetQuestion()
    }

    @Test func asksOnceAYearAndNotifiesOnce() async {
        // Set up by a version that did not ask yet.
        #expect(await !open(at: now).asksAboutSheet)
        #expect(await backend.reminder == SheetReminder(seen: now))

        let model = await open(at: now + year)
        #expect(model.asksAboutSheet && mac.notices.count == 1)
        #expect(mac.notices.first?.isReminder == true)
        #expect(mac.notices.first?.text.contains("other than on this Mac") == true)
        // It is no alarm.
        #expect(!model.needsAttention && model.dog == .asleep && model.title == "Backed up")
        await look(model)
        let restarted = await open(at: now + year + 60)
        #expect(restarted.asksAboutSheet && mac.notices.count == 1)

        await restarted.confirmSheet()
        #expect(!restarted.asksAboutSheet)
        #expect(await !open(at: now + 2 * year).asksAboutSheet)
        #expect(await open(at: now + 2 * year + 60).asksAboutSheet)
        #expect(mac.notices.count == 2)
    }

    @Test(
        arguments: [.failed(reason: "Broken."), .incomplete(missed: [])] as [Status.Outcome])
    func aProblemComesFirst(outcome: Status.Outcome) async {
        await backend.set(SheetReminder(seen: now - year))
        let model = await open(at: now, outcome)
        #expect(model.needsAttention && !model.asksAboutSheet)
        #expect(mac.notices.map(\.isReminder) == [false])
        // Once it is solved, the question comes.
        await backend.set(.idle(.after((now, .complete(vanished: [])))))
        await look(model)
        #expect(model.asksAboutSheet && mac.notices.map(\.isReminder) == [false, true])
        // And a new problem hides it at once, and is notified.
        await backend.set(.idle(.after((now, outcome))))
        await model.refresh()
        #expect(!model.asksAboutSheet && mac.notices.map(\.isReminder) == [false, true, false])
    }

    @Test func aWrongClockDoesNotRepeatIt() async {
        await backend.set(SheetReminder(seen: now))
        // Such as after each start, until the Mac has asked for the time.
        for _ in 0..<3 {
            #expect(await !open(at: Date(timeIntervalSince1970: 0)).asksAboutSheet)
            #expect(await !open(at: now).asksAboutSheet)
        }
        #expect(mac.notices.isEmpty)
        for _ in 0..<3 {
            _ = await open(at: now + 10 * year)
            _ = await open(at: now)
        }
        #expect(mac.notices.count == 1)
        // Answered while the clock was wrong.
        await open(at: now + 10 * year).confirmSheet()
        #expect(await !open(at: now).asksAboutSheet)
        #expect(mac.notices.count == 1)
    }

    @Test func aFileThatCannotBeSavedMeansNoNotification() async {
        await backend.set(SheetReminder(seen: now - year))
        await backend.set(cannotSaveReminder: true)
        let model = await open(at: now)
        #expect(model.asksAboutSheet && mac.notices.isEmpty)
        await model.confirmSheet()
        #expect(model.problem == "It did not work.")
    }

    @Test func whileTurnedOffNothingIsAsked() async {
        await backend.set(SheetReminder(seen: now - year))
        let status = Status.after((now - 60, .complete(vanished: [])))
        await backend.set(.turnedOff(status))
        let model = AppModel(backend: backend, mac: mac, clock: { now })
        await look(model)
        #expect(!model.asksAboutSheet && mac.notices.isEmpty)
        // The question is not lost.
        await backend.set(.idle(status))
        await look(model)
        #expect(model.asksAboutSheet && mac.notices.map(\.isReminder) == [true])
    }

    @Test func withoutNotificationsTheMenuAsks() async {
        await backend.set(SheetReminder(seen: now - year))
        mac.allowsNotifications = false
        let model = await open(at: now)
        #expect(model.asksAboutSheet && mac.notices.isEmpty)
    }

    /// All have the same key.
    @Test func ofSeveralSheetsOneIsEnough() {
        #expect(SheetQuestion.text(sheets: 1).contains("without it"))
        let text = SheetQuestion.text(sheets: 3)
        #expect(text.contains("you need one of them") && !text.contains("cannot"))
    }

    @Test func beforeSetupThereIsNoSheet() async {
        await backend.set(SheetReminder(seen: now - year))
        let model = AppModel(backend: backend, mac: mac, clock: { now })
        await look(model)
        #expect(!model.asksAboutSheet && mac.notices.isEmpty)
    }
}
