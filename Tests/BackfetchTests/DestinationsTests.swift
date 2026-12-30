import AppKit
import BackfetchCore
import Foundation
import SwiftUI
import Testing

@testable import Backfetch

/// The app with several destinations, mostly three.
@MainActor
struct DestinationsTests {
    private let backend: TestBackend
    private let mac = TestMac()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let app: AppModel

    init() async throws {
        backend = try TestBackend(destinations: 3)
        let now = now
        app = AppModel(backend: backend, mac: mac, clock: { now })
    }

    private var complete: Situation { .idle(.after((now - 60, .complete(vanished: [])))) }
    private var failed: Situation { .idle(.after((now - 60, .failed(reason: "Broken.")))) }
    private var incomplete: Situation { .idle(.after((now - 60, .incomplete(missed: [])))) }
    private var noDisk: Situation {
        .idle(.after((now - 3600, .complete(vanished: [])), (now - 60, .waitingForDisk)))
    }
    private var onHotspot: Situation {
        .idle(.after((now - 3600, .complete(vanished: [])), (now - 60, .waitingForWiFi)))
    }
    private var running: Situation {
        .running(DemoData.progress(0.5), .after((now - 60, .complete(vanished: []))))
    }
    private var waiting: Situation {
        .running(.init(phase: .waiting), .after((now - 60, .complete(vanished: []))))
    }

    private func show(_ situations: Situation...) async throws {
        let ids = try #require(try await backend.settings()).destinations.map(\.id)
        for (id, situation) in zip(ids, situations) { await backend.set(situation, for: id) }
        await app.refresh()
    }

    private func id(_ index: Int) -> UUID { app.destinations[index].id }

    // MARK: How things are

    @Test func aHotspotHoldsUpOnlyTheServers() async throws {
        try await show(complete, onHotspot, onHotspot)
        #expect(app.title == "Waiting for Wi-Fi" && app.text == Status.waitingForWiFi)
        #expect(app.dog == .asleep && !app.needsAttention && app.canBackUp)
        #expect(
            app.destinations[1].stateTitle
                == "Waiting for Wi-Fi. Last complete backup: 1 hour ago")
        try await show(noDisk, onHotspot, complete)
        #expect(app.title == "Waiting for “Backup Disk” and “backup.example.com”")
        try await show(running, onHotspot, onHotspot)
        #expect(app.title == "Backing up to “Backup Disk”")
        #expect(mac.notices.isEmpty)
    }

    @Test func aHotspotHidesNoProblem() async throws {
        let done = (now - 9000, Status.Outcome.complete(vanished: []))
        let gap = Status.Outcome.incomplete(missed: [.init(path: "/a", reason: "b")])
        let wait = (now - 60, Status.Outcome.waitingForWiFi)
        try await show(
            complete, .idle(.after((now - 3600, .failed(reason: "Bad key.")), wait)),
            .idle(.after(done, (now - 3600, gap), wait)))
        #expect(app.title == "Needs your attention" && app.dog == .needsAttention)
        #expect(app.text.contains(quoted(app.destinations.dropFirst().map(\.name))))
        #expect(app.destinations[1].text.contains("Bad key."))
        #expect(
            app.destinations.map(\.problemTitle)
                == [nil, "The last backup failed", "The last backup is incomplete"])
        // The list is still there.
        #expect(app.destinations[2].detailsTitle == "Show Missed Files…")
        #expect(app.destinations[2].missedFilesText.contains("1 file or folder was not"))
    }

    @Test func onlyIfAllAreFineItSaysBackedUp() async throws {
        try await show(complete, complete, complete)
        #expect(
            app.destinations.map(\.name) == [
                "Backup Disk", "backup.example.com", "s3.eu-central-1.example.com",
            ])
        #expect(app.title == "Backed up" && app.dog == .asleep && !app.needsAttention)
        #expect(app.text == "The last backup to each of your 3 locations was complete.")
        for other in [failed, incomplete, noDisk, running, waiting, .idle(Status())] {
            for index in 0..<3 {
                var all = [complete, complete, complete]
                all[index] = other
                try await show(all[0], all[1], all[2])
                #expect(app.title != "Backed up")
                // The one that is not is named.
                let words = app.title + app.text
                #expect(words.contains("“\(app.destinations[index].name)”"), "\(words)")
            }
        }
    }

    @Test func theDogNeverHidesAProblemOfOne() async throws {
        let checking = Situation.running(BackupProgress(phase: .checking), Status())
        // From the most to the least important.
        let all: [(Situation, Situation.Dog)] = [
            (failed, .needsAttention), (checking, .checking), (.running(nil, Status()), .backingUp),
            (complete, .asleep),
        ]
        for (index, first) in all.enumerated() {
            for (other, third) in all.enumerated() {
                try await show(first.0, complete, third.0)
                #expect(app.dog == all[min(index, other)].1, "\(first.1), \(third.1)")
            }
        }
    }

    @Test func oneRunsAndTheOthersWait() async throws {
        try await show(waiting, running, waiting)
        #expect(app.title == "Backing up to “backup.example.com”" && app.progress == 0.5)
        #expect(app.destinations[0].stateTitle == "Waiting for its turn")
        #expect(app.destinations.map(\.canStop) == [true, true, true] && !app.canBackUp)
        await app.destinations[2].stop()
        #expect(await backend.calls == [.stop])
        #expect(await backend.calls(for: id(2)) == [.stop])
        #expect(
            app.destinations.map(\.title) == ["Waiting for its turn", "Backing up", "Stopping"])
    }

    /// It has not even been tried, so nothing is wrong.
    @Test func stoppingAFirstBackupThatWaitsIsNoAlarm() async throws {
        let first = Situation.running(.init(phase: .waiting), Status())
        try await show(running, first, complete)
        await app.destinations[1].stop()
        try await show(running, .idle(Status()), complete)
        #expect(app.destinations[1].title == "Stopped" && !app.needsAttention)
        #expect(app.destinations[1].text.hasPrefix("You stopped the last backup."))
        #expect(app.dog == .backingUp && mac.notices.isEmpty)

        // Only until the next one.
        try await show(running, first, complete)
        try await show(running, .idle(Status()), complete)
        #expect(app.destinations[1].needsAttention)
    }

    /// The stop solves nothing.
    @Test func stoppingABackupThatWaitsHidesNoProblem() async throws {
        let old = Status.after((now - 9 * 86_400, .complete(vanished: [])))
        let overdue = Status().shown(addedOn: now - 9 * 86_400, now: now)
        for status in [try #require(failed.status), try #require(incomplete.status), old, overdue] {
            try await show(running, .running(.init(phase: .waiting), status), complete)
            await app.destinations[1].stop()
            try await show(running, .idle(status), complete)
            #expect(app.destinations[1].needsAttention && app.dog == .needsAttention)
        }
    }

    /// One click backs up to all that are not at it already, and one that fails keeps no other from it.
    @Test func backUpNowIsForAll() async throws {
        try await show(complete, running, complete)
        await backend.set(failing: [id(0)])
        await app.backUpNow()
        #expect(await backend.calls(for: id(0)) == [.backUpNow])
        #expect(await backend.calls(for: id(1)).isEmpty)
        #expect(await backend.calls(for: id(2)) == [.backUpNow])
        #expect(app.destinations.map(\.problem) == ["It did not work.", nil, nil])
        #expect(app.destinations[2].title == "Starting" && app.problem == nil && app.canCopy)
    }

    @Test func theMessageNamesOnlyThoseWithAProblem() async throws {
        try await show(failed, complete, incomplete)
        app.copyMessage()
        let lines = try #require(mac.copied.last).split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines[0].hasPrefix("Backup Disk: ") && lines[0].contains("Broken."))
        #expect(lines[1].hasPrefix("s3.eu-central-1.example.com: "))
    }

    // MARK: Notifications

    @Test func aNewProblemIsToldAtOnceWithTheName() async throws {
        try await show(failed, complete, complete)
        try await show(failed, complete, failed)
        #expect(mac.notices.map(\.destination) == [id(0), id(2)])
        #expect(mac.notices[1].text.hasPrefix("s3.eu-central-1.example.com: "))
        #expect(app.iconLabel.contains("“Backup Disk” and “s3.eu-central-1.example.com”"))
    }

    // MARK: Problems that concern all

    @Test(arguments: [true, false])
    func damagedSettingsAreSaidOnce(isAtTheStart: Bool) async throws {
        if !isAtTheStart { try await show(complete, complete, complete) }
        await backend.damageSettings()
        await app.refresh()
        await app.repairJobs()
        #expect(app.destinations.isEmpty && app.needsSetup && app.needsAttention)
        #expect(mac.notices.map(\.text) == [Explanation(DamagedSettings()).brief])
        #expect(!app.canOpenRestore)
    }

    /// That says nothing about what is in the list.
    @Test func settingsThatCannotBeReadHideNothing() async throws {
        try await show(complete, complete, complete)
        await backend.set(cannotReadSettings: true)
        await app.refresh()
        #expect(app.destinations.count == 3 && !app.needsSetup && !app.isEmpty)
        #expect(app.title == "Needs your attention" && mac.notices.count == 1)
        // A backup needs the settings too, so it solves nothing.
        #expect(!app.canBackUp && !app.text.contains("solves"))
        for destination in app.destinations {
            #expect(!destination.needsAttention && !destination.text.contains("solves"))
        }
        await backend.set(cannotReadSettings: false)
        await app.refresh()
        #expect(app.title == "Backed up")
    }

    @Test func theJobsOfAllAreRepaired() async throws {
        try await show(complete, complete, complete)
        await backend.set(
            sharedProblem: TestBackend.Failure(description: "It did not work.\n\nOr so."))
        await backend.set(jobProblem: TestBackend.Failure(description: "Refused."), for: id(0))
        await app.repairJobs()
        for index in 0..<3 { #expect(await backend.calls(for: id(index)) == [.repair]) }
        #expect(app.text == "It did not work." && app.destinations[2].jobProblem == nil)
        #expect(app.moreAboutSharedProblem == "Or so.")
        #expect(
            app.destinations[0].needsAttention && app.destinations[0].text.hasPrefix("Refused."))
        await backend.set(sharedProblem: nil)
        await backend.set(jobProblem: nil, for: id(0))
        await app.repairJobs()
        #expect(app.title == "Backed up")
    }

    /// Also right after the start, before the list was read.
    @Test func theFirstRepairKnowsTheList() async throws {
        await backend.set(complete)
        await app.repairJobs()
        #expect(app.destinations.count == 3)
        for index in 0..<3 { #expect(await backend.calls(for: id(index)) == [.repair]) }
    }

    @Test func turningOffAndOnIsForAllAndNoAlarm() async throws {
        let stopped = Status.after((now - 30, .stopped))
        try await show(complete, .running(nil, Status()), complete)
        for (index, status) in [Status(), stopped, Status()].enumerated() {
            await backend.set(.turnedOff(status), for: id(index))
        }
        await app.turnOff()
        #expect(await backend.calls == [.turnOff])
        #expect(app.title == "Turned off" && app.isDimmed && app.dog == .asleep && !app.canAdd)

        for (index, status) in [Status(), stopped, Status()].enumerated() {
            await backend.set(.idle(status), for: id(index))
        }
        await app.turnOn()
        #expect(app.destinations.map(\.title) == ["Starting", "Starting", "Starting"])
        #expect(mac.notices.isEmpty && !app.isTurnedOff)
        // What comes of the new backup is news.
        await backend.set(failed, for: id(1))
        await app.refresh()
        #expect(mac.notices.map(\.destination) == [id(1)])
    }

    // MARK: Adding and removing

    @Test func aNewOneIsFollowedFromItsFirstBackupOn() async throws {
        try await show(complete, complete, complete)
        let new = SavedDestination(
            destination: .folder(try .init(volume: UUID(), path: "a")), repositoryID: "x",
            diskName: "New")
        var settings = try #require(app.settings)
        settings.add(new)
        await backend.set(settings)
        await backend.set(.idle(Status()), for: new.id)
        let old = app.destinations
        await app.added(new.id, jobProblem: nil)
        app.stopWatching()
        #expect(app.destinations.map(\.name).last == "New" && app.destinations.count == 4)
        #expect(app.destinations.last?.title == "Starting" && !app.needsAttention)
        // What is known about the others stays.
        #expect(zip(old, app.destinations).allSatisfy { $0 === $1 })
    }

    @Test(arguments: 0..<3)
    func everyOneCanBeRemoved(index: Int) async throws {
        try await show(complete, complete, complete)
        await backend.set(failed, for: id(index))
        await app.refresh()
        let told = mac.notices.count
        let removed = app.destinations[index]
        await app.remove(removed)
        #expect(await backend.calls == [.remove(removed.id)])
        #expect(app.destinations.count == 2 && !app.destinations.contains { $0 === removed })
        #expect(app.title == "Backed up" && mac.notices.count == told)
    }

    @Test func withoutAnyItSaysThatNothingIsBackedUp() async throws {
        try await show(complete, complete, complete)
        for left in (0..<3).reversed() {
            await app.remove(app.one)
            #expect(app.destinations.count == left)
        }
        #expect(app.isEmpty && !app.needsSetup && app.canAdd && !app.canTurnOff)
        #expect(app.title == "No backup location" && app.isDimmed && !app.canBackUp)
        #expect(app.text.hasPrefix("Nothing is being backed up"))
        #expect(!app.quitText.contains("go on") && !app.canOpenRestore)
        // The menu has no "Set Up" then.
        #expect(app.setupReminder?.contains("Add a backup location in the menu.") == true)
        #expect(mac.notices.isEmpty)
        let setup = SetupModel(backend: backend, mac: mac, current: app.settings)
        #expect(setup.title == "Add Backup Location" && !setup.isFurther)
        #expect(SetupModel(backend: backend, mac: mac).title == "Set Up Backfetch")
    }

    @Test func removingThatFailsIsSaid() async throws {
        try await show(complete, complete, complete)
        await backend.set(isFailing: true)
        await app.remove(app.destinations[1])
        #expect(app.destinations.count == 3 && app.destinations[1].problem == "It did not work.")
    }

    // MARK: The recovery sheets

    @Test func oneQuestionForAllSheetsAndNotDuringAProblem() async throws {
        await backend.set(SheetReminder(seen: now - 400 * 86_400))
        try await show(complete, complete, failed)
        await app.lookAtSheetQuestion()
        #expect(!app.asksAboutSheet && mac.notices.filter(\.isReminder).isEmpty)
        try await show(complete, complete, complete)
        await app.lookAtSheetQuestion()
        #expect(app.asksAboutSheet)
        #expect(
            mac.notices.filter(\.isReminder).map(\.title)
                == ["Do you still have all 3 recovery sheets?"])
    }

    // MARK: Restoring

    @Test func theUserChoosesFromWhichToRestore() async throws {
        try await show(complete, complete, complete)
        let restore = app.restore
        restore.open(app.destinations)
        #expect(restore.model == nil && restore.source == nil)
        restore.choose(app.destinations[2])
        #expect(restore.model != nil && restore.source === app.destinations[2])
        restore.chooseAgain()
        #expect(restore.model == nil)

        let item = FinderItem(path: "/Users/anna/a.txt", isFolder: false)
        restore.open(item, selection: nil, app.destinations)
        #expect(restore.model == nil && restore.item == item)
        for destination in app.destinations {
            restore.choose(destination)
            #expect(restore.model?.item == item)
            restore.chooseAgain()
        }
        restore.close()
        #expect(restore.item == nil)
    }

    /// The result would be nowhere.
    @Test func oneThatIsBeingRestoredFromStays() async throws {
        try await show(complete, complete, complete)
        app.restore.open(app.destinations)
        app.restore.choose(app.destinations[1])
        let restore = try #require(app.restore.model)
        await restore.load()
        await backend.set(isRestoringForEver: true)
        let snapshot = try #require(restore.snapshot)
        let work = Task { await restore.restore(["/a"], from: snapshot, into: URL(filePath: "/b")) }
        while !restore.isRunning { await Task.yield() }
        #expect(app.canRemove(app.destinations[0]) && !app.canRemove(app.destinations[1]))
        #expect(app.removeHelp(app.destinations[0]) == "Remove the selected backup location")
        #expect(app.removeHelp(app.destinations[1]).contains("being restored"))
        app.restore.chooseAgain()
        app.restore.choose(app.destinations[0])
        app.restore.close()
        #expect(app.restore.model === restore)
        #expect(app.quitText.contains("A restore is still running"))
        work.cancel()
        await work.value
        #expect(app.canRemove(app.destinations[1]))
        await app.remove(app.destinations[1])
        #expect(app.restore.model == nil)
    }

    /// Ending a running backup first can take a minute.
    @Test func noRestoreBeginsFromOneThatIsBeingRemoved() async throws {
        try await show(complete, complete, complete)
        let removed = app.destinations[1]
        app.restore.open(app.destinations)
        app.restore.choose(removed)
        await backend.set(isRemovingForever: true)
        let removal = Task { await app.remove(removed) }
        while await backend.calls.isEmpty { await Task.yield() }
        #expect(app.restore.model == nil && app.restore.source == nil)
        app.restore.choose(removed)
        #expect(app.restore.model == nil)
        app.restore.choose(app.destinations[0])
        #expect(app.restore.source === app.destinations[0])
        await backend.set(isRemovingForever: false)
        await removal.value
        #expect(app.destinations.count == 2 && app.restore.source === app.destinations[0])
    }

    /// The only one is otherwise chosen without a question.
    @Test func theOnlyOneIsNotOpenedWhileItIsBeingRemoved() async throws {
        await backend.set(try .madeUp(DemoData.destinations(1)))
        try await show(complete)
        await backend.set(isRemovingForever: true)
        let removal = Task { await app.remove(app.one) }
        while await backend.calls.isEmpty { await Task.yield() }
        app.restore.open(app.destinations)
        #expect(app.restore.model == nil)
        await backend.set(isRemovingForever: false)
        await removal.value
        #expect(app.isEmpty)
    }

    /// The window can be closed while a restore runs, and the list of missing files is nowhere else.
    @Test func theResultOfARestoreWithoutAWindowStaysUntilItIsSeen() async throws {
        try await show(complete, complete, complete)
        let missed = [MissedItem(path: "/a", reason: "x")]
        let results: [(Result<RestoreResult, TestBackend.Failure>, String, String)] = [
            (.success(.complete), "Your files are back", "Restore: your files are back…"),
            (
                .success(.incomplete(missed: missed, reason: nil)),
                "Some files are missing or damaged", "Restore: files are missing or damaged…"
            ),
            (.failure(.init()), "The restore ran into a problem", "Restore: ran into a problem…"),
        ]
        for (result, title, row) in results {
            mac.notices = []
            #expect(app.restore.menuTitle == "Restore…")
            try await restoreWithoutWindow(result)
            #expect(mac.notices.map(\.title) == [title])
            #expect(mac.notices.map(\.identifier) == ["restore"])
            #expect(app.restore.menuTitle == row)
            #expect(app.restore.hasUnseenProblem == (title != "Your files are back"))
            #expect(app.quitText.contains("You have not seen the result of your last restore"))
            // Setting up again must not hide it.
            let model = app.restore.model
            #expect(app.restore.isOccupied)
            app.restore.open(backend)
            #expect(app.restore.model === model && app.restore.hasWork)
            // Nor must a removal, also if it does not work.
            #expect(app.canRemove(app.destinations[0]) && !app.canRemove(app.destinations[1]))
            #expect(app.removeHelp(app.destinations[1]).contains("have not seen the result"))
            await app.remove(app.destinations[1])
            #expect(app.restore.model === model && app.destinations.count == 3)

            app.restore.open(app.destinations)
            #expect(app.restore.model === model && app.restore.menuTitle == "Restore…")
            #expect(!app.quitText.contains("restore") && !app.restore.hasUnseenProblem)
            #expect(!app.restore.isOccupied && app.canRemove(app.destinations[1]))
            app.restore.close()
            #expect(app.restore.model == nil && mac.notices.count == 1)
        }
    }

    /// Nobody can open the restore again then, and the backups may be the way out.
    @Test(arguments: [true, false])
    func damagedSettingsDoNotHideTheResultOfARestore(isWindowClosed: Bool) async throws {
        try await show(complete, complete, complete)
        try await restoreWithoutWindow(
            .success(.incomplete(missed: [.init(path: "/a", reason: "x")], reason: nil)))
        if !isWindowClosed { app.restore.open(app.destinations) }
        let model = try #require(app.restore.model)
        await backend.damageSettings()
        await app.refresh()
        #expect(app.isDamaged && app.destinations.isEmpty)
        #expect(app.restore.model === model && app.canOpenRestore)
        #expect(app.restore.hasUnseenProblem == isWindowClosed)
        app.restore.open(app.destinations)
        app.restore.close()
        #expect(app.restore.model == nil && !app.canOpenRestore)
    }

    /// Whoever sees the window needs no notification, and whoever stops a restore knows it.
    @Test func aRestoreIsOnlyNotifiedAboutIfItsWindowIsClosed() async throws {
        try await show(complete, complete, complete)
        app.restore.open(app.destinations)
        app.restore.choose(app.destinations[1])
        let restore = try #require(app.restore.model)
        await restore.load()
        let snapshot = try #require(restore.snapshot)
        await restore.restore(["/a"], from: snapshot, into: URL(filePath: "/b"))
        #expect(mac.notices.isEmpty)
        restore.closeResult()

        await backend.set(isRestoringForEver: true)
        let work = Task { await restore.restore(["/a"], from: snapshot, into: URL(filePath: "/b")) }
        while !restore.isRunning { await Task.yield() }
        app.restore.close()
        work.cancel()
        await work.value
        #expect(restore.work.title == "The restore was stopped" && mac.notices.isEmpty)
        #expect(app.restore.menuTitle == "Restore: stopped…")
        #expect(!app.quitText.contains("restore") && app.canRemove(app.destinations[1]))
    }

    private func restoreWithoutWindow(
        _ result: Result<RestoreResult, TestBackend.Failure>
    ) async throws {
        app.restore.open(app.destinations)
        app.restore.choose(app.destinations[1])
        let restore = try #require(app.restore.model)
        await restore.load()
        await backend.set(isRestoringForEver: true)
        await backend.set(result)
        let snapshot = try #require(restore.snapshot)
        let work = Task { await restore.restore(["/a"], from: snapshot, into: URL(filePath: "/b")) }
        while !restore.isRunning { await Task.yield() }
        app.restore.close()
        #expect(app.restore.menuTitle == "Restore: still running…")
        await backend.set(isRestoringForEver: false)
        await work.value
    }

    /// Backups opened with a typed key are not those of this Mac.
    @Test func otherBackupsAreNotCalledThoseOfADestination() async throws {
        try await show(complete, complete, complete)
        app.restore.open(backend)
        #expect(app.restore.isForOthers && app.restore.isKept && app.restore.source == nil)
        app.restore.close()
        #expect(!app.restore.isForOthers && app.restore.model == nil)
    }

    /// The number is ours, and Finder does not show it.
    @Test func twoDisksOfTheSameNameAreNotGivenNamesThatDoNotExist() throws {
        let disks = try (1...2).map { _ in
            SavedDestination(
                destination: .folder(try .init(volume: UUID(), path: "Backfetch")),
                repositoryID: "x", diskName: "Untitled")
        }
        let saved = try BackupSettings.madeUp(disks).destinations
        #expect(saved.map(\.name) == ["Untitled", "Untitled 2"])
        for disk in saved {
            #expect(disk.destination.words == "The folder “Backfetch” on this disk")
        }
    }

    /// The only way to the backups of one that was removed, also with one left and while turned off.
    @Test func theQuestionCanBeOpenedWithOnlyOneLeft() async throws {
        try await show(complete, complete, complete)
        await app.remove(app.destinations[0])
        await app.remove(app.destinations[0])
        app.restore.open(app.destinations)
        #expect(app.restore.source === app.one)
        app.restore.chooseAgain()
        #expect(app.restore.model == nil)
        app.restore.open(backend)
        #expect(app.restore.isForOthers)
    }

    // MARK: The menu

    private func menu(maxHeight: Double) -> NSHostingView<MenuView> {
        let view = NSHostingView(
            rootView: MenuView(
                app: app, open: { _ in }, showSheet: {}, quit: {}, maxHeight: maxHeight))
        view.frame.size = view.fittingSize
        view.layoutSubtreeIfNeeded()
        return view
    }

    private func canScroll(_ view: NSView) -> Bool {
        view is NSScrollView || view.subviews.contains { canScroll($0) }
    }

    @Test func fiveFitOnASmallScreen() async throws {
        await backend.set(try .madeUp(DemoData.destinations(5)))
        try await show(complete, running, waiting, noDisk, complete)
        #expect(app.destinations.count == 5)
        let five = menu(maxHeight: 700)
        #expect(five.frame.height < 700 && !canScroll(five))
    }

    /// Otherwise "Settings…" and "Quit Backfetch" would be below the screen.
    @Test func theMenuIsNeverHigherThanTheScreen() async throws {
        let missed = (1...4).map { MissedItem(path: "/Users/a/Documents/\($0)", reason: "x") }
        let bad = Situation.idle(.after((now - 60, .incomplete(missed: missed))))
        try await show(bad, bad, bad)
        let whole = menu(maxHeight: .infinity)
        #expect(whole.frame.height > 700 && !canScroll(whole))
        let limited = menu(maxHeight: 700)
        #expect(limited.frame.height == 700 && canScroll(limited))
        #expect(limited.frame.width == whole.frame.width)
        for _ in 0..<2 { await app.remove(app.destinations[1]) }
        try await show(complete)
        let one = menu(maxHeight: 700)
        #expect(one.frame.height < 500 && !canScroll(one))
    }
}
