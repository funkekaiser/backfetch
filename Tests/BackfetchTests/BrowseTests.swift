import AppKit
import BackfetchCore
import Foundation
import SwiftUI
import Testing

@testable import Backfetch
@testable import BackfetchEngine

/// "Browse Backups in Finder".
@MainActor
struct BrowseTests {
    private let mac = TestMac()

    private func app(_ count: Int) async throws -> (AppModel, TestBackend) {
        let backend = try TestBackend(destinations: count)
        await backend.set(.idle(.after((.now - 60, .complete(vanished: [])))))
        let app = AppModel(backend: backend, mac: mac)
        await app.refresh()
        return (app, backend)
    }

    /// Lets the other tasks go on until this is true.
    private func wait(until isTrue: () async -> Bool) async throws {
        let limit = ContinuousClock.now + .seconds(120)
        while !(await isTrue()) {
            try #require(ContinuousClock.now < limit, "it did not happen in time")
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private func browse(_ app: AppModel) async throws {
        app.browse.open(app.destinations)
        try await wait { app.browse.work != .connecting }
    }

    // MARK: Opening

    @Test func theOnlyLocationOpensAtOnce() async throws {
        let (app, backend) = try await app(1)
        let volume = TestVolume()
        await backend.set(.success(volume))
        app.browse.open(app.destinations)
        // So that the window says that something happens.
        #expect(app.browse.work == .connecting)
        try await wait { app.browse.work == .done }
        #expect(mac.openedInFinder == [volume.folder])

        // It is there already: only its window comes to the front.
        app.browse.close()
        app.browse.open(app.destinations)
        #expect(app.browse.work == .done && mac.openedInFinder == [volume.folder, volume.folder])
        #expect(await backend.calls == [.mountBackups])
    }

    /// The app never chooses for the user, and never shows the backups of another location.
    @Test func withSeveralTheUserChooses() async throws {
        let (app, backend) = try await app(3)
        try await browse(app)
        #expect(app.browse.work == .choosing && mac.openedInFinder.isEmpty)
        #expect(await backend.calls.isEmpty)
        let (first, second) = (TestVolume(), TestVolume())
        await backend.set(.success(first))
        app.browse.choose(app.destinations[1])
        try await wait { app.browse.work == .done }
        #expect(await backend.calls(for: app.destinations[1].id) == [.mountBackups])

        await backend.set(.success(second))
        try await browse(app)
        #expect(app.browse.work == .choosing && app.browse.destination == nil)
        app.browse.choose(app.destinations[2])
        try await wait { app.browse.work == .done }
        app.browse.close()
        app.browse.choose(app.destinations[1])
        #expect(mac.openedInFinder == [first.folder, second.folder, first.folder])
    }

    @Test func afterEjectingInFinderItIsOpenedAnew() async throws {
        let (app, backend) = try await app(1)
        let old = TestVolume()
        await backend.set(.success(old))
        try await browse(app)
        #expect(app.browse.hasVolumes && app.quitText.contains("” is ejected from Finder."))
        try old.ejectNow()
        #expect(!app.browse.hasVolumes && !app.quitText.contains("ejected"))
        let new = TestVolume()
        await backend.set(.success(new))
        try await browse(app)
        #expect(mac.openedInFinder.last == new.folder && app.browse.hasVolumes)
    }

    /// Also if the disk only wakes up long afterwards.
    @Test func cancellingLeavesNothingBehind() async throws {
        let (app, backend) = try await app(2)
        let volume = TestVolume()
        await backend.set(.success(volume))
        await backend.set(isMountingForEver: true)
        app.browse.choose(app.destinations[0])
        try await wait { await backend.calls == [.mountBackups] }
        app.browse.close()
        #expect(app.browse.work == .choosing)
        await backend.set(isMountingForEver: false)
        try await wait { volume.isForced }
        #expect(app.browse.work == .choosing && mac.openedInFinder.isEmpty)
        #expect(!app.browse.hasVolumes)
    }

    @Test func aProblemIsSaidAndCanBeTriedAgain() async throws {
        let (app, backend) = try await app(1)
        await backend.set(.failure(DestinationNotConnected()))
        try await browse(app)
        #expect(app.browse.work == .failed(BrowseProblem("\(DestinationNotConnected())")))
        let problem = BrowseProblem("No answer.", details: "dial tcp", needsKeys: true)
        await backend.set(.failure(problem))
        try await browse(app)
        #expect(app.browse.work == .failed(problem) && mac.openedInFinder.isEmpty)
        await backend.set(.success(TestVolume()))
        app.browse.choose(app.destinations[0])
        try await wait { app.browse.work == .done }
    }

    /// Nothing is wrong then.
    @Test func beforeTheFirstBackupThereIsNoProblem() async throws {
        let (app, backend) = try await app(1)
        await backend.set(.failure(NoBackupsYet()))
        try await browse(app)
        #expect(app.browse.work == .noBackups && mac.openedInFinder.isEmpty)
    }

    /// Without a word, the user would take the others for all there are.
    @Test func damagedBackupsAreNotLeftOutInSilence() async throws {
        let (app, backend) = try await app(1)
        await backend.set(.success(TestVolume(areSomeDamaged: true)))
        try await browse(app)
        #expect(app.browse.work == .someAreDamaged && mac.openedInFinder.count == 1)
    }

    /// The window closes itself, but not while it has something to say.
    @Test func theWindowClosesOnceTheBackupsAreInFinder() async throws {
        for (volume, closes) in [
            (TestVolume(), true), (TestVolume(areSomeDamaged: true), false),
        ] {
            let (app, backend) = try await app(1)
            await backend.set(.success(volume))
            await backend.set(isMountingForEver: true)
            app.browse.open(app.destinations)
            var isClosed = false
            let host = NSHostingView(
                rootView: BrowseWindow(app: app, model: app.browse, close: { isClosed = true }))
            host.layoutSubtreeIfNeeded()
            #expect(!isClosed)
            await backend.set(isMountingForEver: false)
            try await wait { app.browse.work != .connecting }
            for _ in 0..<20 {
                host.layoutSubtreeIfNeeded()
                try await Task.sleep(for: .milliseconds(10))
            }
            if closes {
                try await wait {
                    host.layoutSubtreeIfNeeded()
                    return isClosed
                }
            }
            #expect(isClosed == closes)
        }
    }

    // MARK: Ejecting

    @Test func removingALocationEjectsItFirst() async throws {
        let (app, backend) = try await app(2)
        let volume = TestVolume()
        await backend.set(.success(volume))
        let destination = app.destinations[0]
        app.browse.choose(destination)
        try await wait { app.browse.work == .done }

        // Nothing is changed while a program uses it, and it is said which one.
        volume.set(isInUse: true)
        await app.remove(destination)
        #expect(await backend.calls == [.mountBackups])
        #expect(app.destinations.count == 2 && volume.folder != nil)
        #expect(destination.problem?.words.hasPrefix("“Preview” still has something from") == true)

        volume.set(isInUse: false)
        await app.remove(destination)
        #expect(volume.folder == nil && !volume.isForced && app.destinations.count == 1)
    }

    /// Or its volume would stay although the location is gone.
    @Test func aLocationThatIsBeingRemovedCannotBeOpened() async throws {
        let (app, backend) = try await app(2)
        await backend.set(isRemovingForever: true)
        let destination = app.destinations[0]
        let removal = Task { await app.remove(destination) }
        try await wait { await backend.calls == [.remove(destination.id)] }
        app.browse.choose(destination)
        #expect(app.browse.work == .choosing)
        await backend.set(isRemovingForever: false)
        await removal.value
        #expect(app.destinations.count == 1 && !app.browse.hasVolumes)
        #expect(await backend.calls == [.remove(destination.id)])
    }

    /// The volume can become damaged, or be opened with damaged backups, long before the next click.
    @Test func anOpenVolumeStillSaysThatBackupsAreDamaged() async throws {
        let (app, backend) = try await app(1)
        await backend.set(.success(TestVolume(areSomeDamaged: true)))
        try await browse(app)
        app.browse.close()
        app.browse.open(app.destinations)
        #expect(app.browse.work == .someAreDamaged && mac.openedInFinder.count == 2)
    }

    @Test func quittingEjectsAllAndNeverForcesItInSilence() async throws {
        let (app, backend) = try await app(2)
        #expect(await app.prepareToQuit())
        let volumes = [TestVolume(), TestVolume()]
        for (destination, volume) in zip(app.destinations, volumes) {
            await backend.set(.success(volume))
            app.browse.close()
            app.browse.choose(destination)
            try await wait { app.browse.work == .done }
        }
        volumes[1].set(isInUse: true)
        app.isAskingToQuit = true
        #expect(await !app.prepareToQuit())
        #expect(app.isAskingToQuit && app.ejectProblem?.contains("Preview") == true)
        #expect(volumes[1].folder != nil)

        // Whoever goes back is asked again the next time.
        app.isAskingToQuit = false
        #expect(app.ejectProblem == nil)
        #expect(await !app.prepareToQuit())
        // "Quit Anyway"
        #expect(await app.prepareToQuit())
        #expect(volumes.allSatisfy { $0.folder == nil } && volumes[1].isForced)
    }

    @Test func quittingCanBeCancelledWhileEjecting() async throws {
        for isInUse in [false, true] {
            let (app, backend) = try await app(1)
            let volume = TestVolume()
            await backend.set(.success(volume))
            try await browse(app)
            volume.set(isBusy: true)
            volume.set(isInUse: isInUse)
            app.isAskingToQuit = true
            let quitting = Task { await app.prepareToQuit() }
            try await wait { app.isEjecting }
            app.cancelQuitting()
            #expect(!app.isAskingToQuit)
            volume.set(isBusy: false)
            #expect(await !quitting.value)
            // It does not ask again by itself.
            #expect(!app.isAskingToQuit && app.ejectProblem == nil && !app.isEjecting)
            volume.set(isInUse: false)
            #expect(await app.prepareToQuit())
        }
    }

    // MARK: With everything real

    /// The app with real backups to two locations. The volume is hidden from Finder. GitHub's Macs may not mount one.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["CI"] == nil))
    func showsTheBackupsOfTheChosenLocation() async throws {
        let program = try RealProgram()
        _ = try program.addDestination(named: "Second")
        #expect(try program.runJob(1).code == 0)
        var backend = try program.backend()
        // The volume leaves 4 GB free, and the disk in memory for the tests has little more than that.
        backend.volumes = FileManager.default.temporaryDirectory
            .appending(path: "backfetch-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: backend.volumes) }
        backend.hidesVolumes = true
        let app = AppModel(backend: backend, mac: mac)
        await app.refresh()
        app.browse.choose(try #require(app.destinations.last))
        try await wait { app.browse.work != .connecting }
        #expect(app.browse.work == .done)
        let volume = try #require(mac.openedInFinder.first)
        #expect(volume.lastPathComponent == "Backups on Second")
        let files = FileManager.default
        let day = try #require(try files.contentsOfDirectory(atPath: volume.path).first)
        let time = try #require(
            try files.contentsOfDirectory(atPath: volume.appending(path: day).path).first)
        #expect(
            try String(
                contentsOf: volume.appending(path: "\(day)/\(time)/Home Folder/one.txt"),
                encoding: .utf8) == "one")
        #expect(await app.prepareToQuit())
        #expect(!files.fileExists(atPath: volume.path))
        // The first one has no backup yet.
        try await browse(app)
        app.browse.choose(try #require(app.destinations.first))
        try await wait { app.browse.work != .connecting }
        #expect(app.browse.work == .noBackups)
    }
}
