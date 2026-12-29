import AppKit
import BackfetchCore
import Foundation
import SwiftUI
import Testing

@testable import Backfetch

/// The app with two places for the backups.
@MainActor
struct PlacesTests {
    private let backend = TestBackend()
    private let secondBackend = TestBackend()
    private let mac = TestMac()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let places: Places

    init() async throws {
        var disk = try DemoData.configuration()
        disk.placeName = "T7"
        await backend.set(disk)
        await secondBackend.set(try DemoData.onServer(sizeLimit: 1))
        let now = now
        places = Places(
            first: AppModel(backend: backend, mac: mac, clock: { now }),
            second: AppModel(place: .second, backend: secondBackend, mac: mac, clock: { now }))
    }

    private var complete: Situation { .idle(.after((now - 60, .complete(vanished: [])))) }
    private var failed: Situation { .idle(.after((now - 60, .failed(reason: "Broken.")))) }

    private func show(_ first: Situation, _ second: Situation) async {
        await backend.set(first)
        await secondBackend.set(second)
        await places.refresh()
    }

    @Test func withoutASecondPlaceNothingMentionsIt() async {
        await show(failed, .notSetUp)
        let alone = AppModel(backend: backend, mac: TestMac(), clock: { [now] in now })
        await alone.refresh()
        let first = places.first
        #expect(places.listed.map(\.place) == [.first])
        #expect(first.name == nil && first.restoreTitle == "Restore")
        #expect(first.title == alone.title && first.text == alone.text)
        #expect(first.quitText == alone.quitText)
        #expect(places.iconLabel == "Backfetch: Needs your attention")
        #expect(mac.notices == (alone.mac as? TestMac)?.notices && mac.notices.count == 1)
        #expect(mac.notices.first?.identifier == "problem")
        first.copyMessage()
        #expect(mac.copied == [first.details])
    }

    @Test func eachPlaceHasANameAndItsOwnWords() async {
        await show(complete, .running(nil, Status()))
        #expect(places.listed.map(\.name) == ["T7", "backup.example.com"])
        #expect(places.iconLabel == "Backfetch: T7: Backed up. backup.example.com: Backing up")
        #expect(places.first.canBackUp && !places.first.canStop)
        #expect(!places.second.canBackUp && places.second.canStop)
        #expect(places.second.restoreTitle == "Restore from “backup.example.com”")
        await places.second.stop()
        #expect(await secondBackend.calls == [.stop])
        #expect(await backend.calls.isEmpty)
    }

    @Test func placesWithTheSameNameCanBeToldApart() async throws {
        await backend.set(try DemoData.onServer(sizeLimit: 1))
        await show(complete, complete)
        #expect(
            places.listed.map(\.name) == [
                "First place (backup.example.com)", "Second place (backup.example.com)",
            ])
    }

    @Test func theDogNeverHidesAProblemOfOnePlace() async {
        let checking = Situation.running(BackupProgress(phase: .checking), Status())
        // From the most to the least important.
        let all: [(Situation, Situation.Dog)] = [
            (failed, .needsAttention), (checking, .checking), (.running(nil, Status()), .backingUp),
            (complete, .asleep),
        ]
        for (index, first) in all.enumerated() {
            for (other, second) in all.enumerated() {
                await show(first.0, second.0)
                #expect(places.dog == all[min(index, other)].1, "\(first.1), \(second.1)")
            }
        }
    }

    @Test func twoProblemsMeanTwoNotifications() async {
        await show(failed, failed)
        #expect(mac.notices.count == 2 && Set(mac.notices.map(\.identifier)).count == 2)
        #expect(mac.notices.contains { $0.place == .first && $0.text.hasPrefix("T7: ") })
        #expect(
            mac.notices.contains {
                $0.place == .second && $0.text.hasPrefix("backup.example.com: ")
            })
        places.second.copyMessage()
        #expect(mac.copied.last?.hasPrefix("backup.example.com: ") == true)
    }

    @Test func damagedSettingsOfTheFirstPlaceAreOneProblem() async {
        await show(complete, complete)
        await backend.damageSettings()
        await secondBackend.damageSettings()
        await places.first.refresh()
        await places.refresh()
        #expect(places.listed.map(\.place) == [.first] && places.first.needsSetup)
        #expect(mac.notices.map(\.text) == [DamagedSettings().description])
    }

    /// The second place can see it before the first one does.
    @Test(arguments: [true, false])
    func damagedSettingsOfTheFirstPlaceAreSaidOnce(isAtTheStart: Bool) async {
        if !isAtTheStart { await show(complete, complete) }
        await backend.damageSettings()
        await secondBackend.damageSettings()
        await places.refresh()
        await places.refresh()
        #expect(places.listed.map(\.place) == [.first])
        #expect(mac.notices.map(\.place) == [.first])
    }

    @Test func withDamagedSettingsOfTheFirstPlaceTheSecondCanStillRestore() async {
        await show(complete, complete)
        await backend.damageSettings()
        await secondBackend.damageSettings()
        await places.refresh()
        #expect(places.restorable.map(\.place) == [.second])
        #expect(places.second.restoreTitle == "Restore from “backup.example.com”")
    }

    /// "Nothing was found" must say where.
    @Test func theSearchedPlaceHasANameAlsoIfThereIsOnlyOne() async throws {
        await show(complete, .notSetUp)
        #expect(places.first.restoreName == nil && places.first.searchedPlace == "T7")
        await backend.set(try DemoData.onServer(sizeLimit: 1))
        await show(complete, complete)
        #expect(places.second.searchedPlace == "Second place (backup.example.com)")
        places.showInRestore(HangingBackups())
        #expect(places.first.searchedPlace == nil)
    }

    /// Backups opened with a typed key are not those of this Mac.
    @Test func onlyPlacesWithBackupsOfThisMacAreSearchedForAnItem() async throws {
        await show(complete, complete)
        #expect(places.searchable.map(\.place) == [.first, .second])
        await backend.damageSettings()
        await secondBackend.damageSettings()
        await places.refresh()
        places.showInRestore(HangingBackups())
        let restore = places.first.restore
        await restore.load()
        let snapshot = try #require(restore.snapshot)
        let work = Task {
            await restore.restore(["/a"], from: snapshot, into: URL(filePath: "/b"))
        }
        while !restore.isRunning { await Task.yield() }
        #expect(places.restorable.map(\.place) == [.first, .second])
        #expect(places.searchable.map(\.place) == [.second])
        work.cancel()
        await work.value
    }

    /// They can be opened in the setup of either place, also before there is a second one.
    @Test func aRestoreOfOtherBackupsStaysInTheMenu() async throws {
        await show(complete, .notSetUp)
        #expect(places.restorable.map(\.place) == [.first])
        places.showInRestore(HangingBackups())
        for model in [places.first, places.second] {
            if model.place == .second { model.showInRestore(HangingBackups()) }
            let restore = model.restore
            await restore.load()
            let work = Task {
                await restore.restore(
                    ["/a"], from: try #require(restore.snapshot), into: URL(filePath: "/b"))
            }
            while !restore.isRunning { await Task.yield() }
            #expect(places.first.quitText.contains("A restore is still running"))
            #expect(places.restorable.contains { $0.restore === restore })
            work.cancel()
            _ = await work.result
        }
    }

    /// Nothing would be backed up any more, and that must not look like a Mac without backups.
    @Test func aMissingFirstPlaceIsNotHidden() async {
        await secondBackend.damageSettings()
        await show(.notSetUp, .notSetUp)
        #expect(places.listed.count == 2 && places.dog == .needsAttention)
        #expect(mac.notices.count == 1)
    }

    @Test func damagedSettingsOfTheSecondPlaceSayWhatGoesOn() async {
        await secondBackend.damageSettings(of: .second)
        await show(complete, complete)
        #expect(places.listed.count == 2 && places.second.needsSetup && !places.first.needsSetup)
        #expect(places.first.title == "Backed up")
        #expect(places.second.text == DamagedSettings(place: .second).description)
        #expect(places.second.canRemove)
    }

    @Test func turningOffAndOnIsForBothAndNoAlarm() async {
        let running = Situation.running(nil, Status())
        await show(complete, running)
        let stopped = Status.after((now - 30, .failed(reason: "It was stopped.")))
        await secondBackend.set(.turnedOff(stopped))
        await backend.set(.turnedOff(Status()))
        await places.first.turnOff()
        #expect(await backend.calls == [.turnOff])
        #expect(await secondBackend.calls.isEmpty)
        #expect(places.listed.map(\.title) == ["Turned off", "Turned off"])
        #expect(places.isDimmed && places.dog == .asleep)

        await secondBackend.set(.idle(stopped))
        await backend.set(.idle(Status()))
        await places.first.turnOn()
        #expect(places.listed.map(\.title) == ["Starting", "Starting"])
        #expect(mac.notices.isEmpty)
        // What comes of the new backup is news.
        await secondBackend.set(failed)
        await places.second.refresh()
        #expect(mac.notices.map(\.place) == [.second])
    }

    /// No backup comes of it, and the state says why.
    @Test func turningOnWithDamagedSettingsOfTheSecondPlaceSaysSoAtOnce() async {
        await show(.turnedOff(Status()), .turnedOff(nil))
        #expect(mac.notices.isEmpty && places.isDimmed)
        await backend.set(.idle(Status()))
        await secondBackend.damageSettings(of: .second)
        await places.first.turnOn()
        #expect(places.second.title == "Needs your attention" && places.second.needsSetup)
        #expect(mac.notices.map(\.place) == [.second])
    }

    /// Otherwise "Settings…" and "Quit Backfetch" would be below the screen.
    @Test func theMenuIsNeverHigherThanTheScreen() async throws {
        func menu(maxHeight: Double) -> NSHostingView<MenuView> {
            let view = NSHostingView(
                rootView: MenuView(
                    places: places, open: { _, _ in }, showSheet: {}, quit: {},
                    maxHeight: maxHeight))
            view.frame.size = view.fittingSize
            view.layoutSubtreeIfNeeded()
            return view
        }
        func canScroll(_ view: NSView) -> Bool {
            view is NSScrollView || view.subviews.contains(where: canScroll)
        }
        await show(complete, .notSetUp)
        let one = menu(maxHeight: 700)
        #expect(one.frame.height < 500 && !canScroll(one))

        let missed = (1...4).map { MissedItem(path: "/Users/a/Documents/\($0)", reason: "x") }
        await show(
            .idle(.after((now - 60, .incomplete(missed: missed)))),
            .idle(.after((now - 60, .incomplete(missed: missed)))))
        let whole = menu(maxHeight: .infinity)
        #expect(whole.frame.height > 700 && !canScroll(whole))
        let limited = menu(maxHeight: 700)
        #expect(limited.frame.height == 700 && canScroll(limited))
        #expect(limited.frame.width == whole.frame.width)
    }

    @Test func aNewFirstPlaceTurnsOnTheSecondToo() async {
        await show(complete, complete)
        await places.first.setupFinished(jobProblem: nil)
        places.first.stopWatching()
        #expect(await secondBackend.calls == [.repair])
    }

    @Test func removingEndsAllMention() async {
        await show(complete, failed)
        let told = mac.notices.count
        #expect(!places.first.canRemove && places.second.canRemove)
        await places.second.remove()
        #expect(await secondBackend.calls == [.removeSecondPlace])
        #expect(places.listed.map(\.place) == [.first] && places.first.name == nil)
        #expect(places.dog == .asleep && mac.notices.count == told)
    }

    @Test func removingThatFailsIsSaid() async {
        await show(complete, complete)
        await secondBackend.set(isFailing: true)
        await places.second.remove()
        #expect(places.listed.count == 2 && places.second.problem == "It did not work.")
    }

    @Test func oneQuestionForBothSheetsAndNotDuringAProblem() async {
        await backend.set(SheetReminder(seen: now - 400 * 86_400))
        await secondBackend.set(SheetReminder(seen: now - 400 * 86_400))
        await show(complete, failed)
        for place in places.listed { await place.lookAtSheetQuestion() }
        #expect(!places.first.asksAboutSheet && mac.notices.filter(\.isReminder).isEmpty)
        await show(complete, complete)
        for place in places.listed { await place.lookAtSheetQuestion() }
        #expect(places.first.asksAboutSheet && !places.second.asksAboutSheet)
        #expect(
            mac.notices.filter(\.isReminder).map(\.title) == [SheetQuestion.title(hasTwo: true)])
    }

    @Test func otherBackupsAreNotCalledThoseOfThePlace() async {
        await show(complete, complete)
        #expect(places.first.restoreTitle == "Restore from “T7”")
        places.first.showInRestore(secondBackend)
        #expect(places.first.restoreTitle == "Restore")
        places.first.restoreWindowClosed()
        #expect(places.first.restoreTitle == "Restore from “T7”")
    }
}

/// Backups whose restore takes until it is cancelled.
private struct HangingBackups: StoredBackups {
    func snapshots() -> [Snapshot] { DemoData.snapshots(now: Date()) }
    func files(in snapshotID: String, folder: String) -> [BackedUpItem] { [] }
    func versions(
        of path: String, in snapshots: [Snapshot],
        onProgress: @escaping @Sendable (SearchProgress) -> Void
    ) throws -> FileVersions { throw CancellationError() }
    func restore(
        _ paths: [String], from snapshotID: String, into folder: URL,
        onProgress: @escaping @Sendable (RestoreProgress) -> Void
    ) async throws -> RestoreResult {
        try await Task.sleep(for: .seconds(600))
        throw CancellationError()
    }
}
