import BackfetchCore
import Foundation
import Testing

@testable import Backfetch

@MainActor
struct SettingsModelTests {
    /// Otherwise a backup would be incomplete without a word before.
    @Test func aFolderStandsInTheWayUnlessResticLeavesItOut() throws {
        var selection = Selection()
        try selection.leaveOut("/Users/a/\u{FC}", home: "/Users/a")
        let left = FolderAccess(path: "/Users/a/\u{FC}/b", answer: .refused)
        let other = FolderAccess(path: "/Users/a/u\u{308}/b", answer: .refused)
        let blocked = selection.blocked(in: [left, other], home: "/Users/a").map {
            Array($0.path.utf8)
        }
        #expect(blocked == [Array(other.path.utf8)])
    }

    private let backend = TestBackend()
    private let mac = TestMac()

    @Test func leavesOutAllOrNothing() async throws {
        let model = SettingsModel(try await app(DemoData.destinations(1)))
        let before = model.leftOut
        await model.leaveOut(paths: ["\(mac.home)/Projects", "/Volumes/Other"])
        #expect(model.leftOut == before)
        #expect(model.problem?.words.contains("/Volumes/Other") == true)
        #expect(await backend.calls.isEmpty)

        // Finder gives folders with a slash at the end.
        await model.leaveOut([URL(filePath: "\(mac.home)/Projects", directoryHint: .isDirectory)])
        #expect(model.leftOut == before + ["\(mac.home)/Projects"])
        #expect(model.problem == nil)
        await model.include(Set(before))
        #expect(model.leftOut == ["\(mac.home)/Projects"])
    }

    @Test func aChangeThatIsNotSavedIsNotShown() async throws {
        let app = try await app(DemoData.destinations(1))
        await backend.set(isFailing: true)
        let model = SettingsModel(app)
        let before = model.leftOut
        await model.leaveOut(paths: ["\(mac.home)/Projects"])
        #expect(model.leftOut == before && model.problem == "It did not work.")
    }

    @Test func turnsAppDataOnAndOff() async throws {
        let model = SettingsModel(try await app(DemoData.destinations(1)))
        let leftOut = model.leftOut
        #expect(!model.includesAppData)
        // In a folder that is left out, so it does not matter.
        let ignored = FolderAccess(path: "\(leftOut[0])/a", answer: .refused)
        await backend.set(access: [ignored])
        await model.setAppData(true)
        #expect(model.includesAppData && model.leftOut == leftOut && model.problem == nil)
        #expect(await backend.configuration?.selection?.parts == [.appData])
        #expect(await backend.calls.last == .askForFolders)

        // Then less is opened than before, so there is nothing to ask.
        let asked = await backend.calls.count { $0 == .askForFolders }
        await model.setAppData(false)
        #expect(!model.includesAppData && model.problem == nil)
        #expect(await backend.calls.count { $0 == .askForFolders } == asked)

        await backend.set(
            access: [ignored, .init(path: "\(mac.home)/Library/Mail", answer: .refused)])
        await model.setAppData(true)
        #expect(model.includesAppData)
        #expect(model.problem?.words.contains("“~/Library/Mail”") == true)
        await model.setAppData(false)
        #expect(model.problem == nil)

        await backend.set(isWaitingForAnswer: true)
        let change = Task { await model.setAppData(true) }
        while !model.isAskingForFolders { await Task.yield() }
        while await backend.calls.count(where: { $0 == .askForFolders }) < 3 { await Task.yield() }
        model.stopAsking()
        await change.value
        #expect(model.includesAppData && model.problem == nil && !model.isBusy)
    }

    @Test func aChoiceThatIsNotSavedIsNotShown() async throws {
        let app = try await app(DemoData.destinations(1))
        await backend.set(isFailing: true)
        let model = SettingsModel(app)
        await model.setAppData(true)
        #expect(!model.includesAppData && model.problem == "It did not work.")
        await model.setOpensAtLogin(false)
        #expect(model.opensAtLogin && model.problem == "It did not work.")
        await backend.set(isFailing: false)
        await model.setOpensAtLogin(false)
        #expect(!model.opensAtLogin && model.problem == nil)
        #expect(await backend.configuration?.opensAtLogin == false)
    }

    // MARK: One destination

    /// The app with these destinations.
    private func app(_ destinations: [SavedDestination]) async throws -> AppModel {
        await backend.set(try .madeUp(destinations))
        await backend.set(.idle(.after((.now - 60, .failed(reason: "No key.")))))
        let app = AppModel(backend: backend, mac: mac)
        await app.refresh()
        return app
    }

    /// The window with the settings can be open meanwhile.
    @Test func theListShowsWhatSetupHasLeftOut() async throws {
        let app = try await app([DemoData.disk()])
        let model = SettingsModel(app)
        var selection = try #require(app.settings?.selection)
        try selection.leaveOut("\(mac.home)/Projects", home: mac.home)
        try await backend.change(selection)
        await app.refresh()
        #expect(model.leftOut == selection.leftOut)
    }

    /// The window with missed files can leave one out while the settings are open.
    @Test func allWindowsShowTheSameSettings() async throws {
        let app = try await app([DemoData.disk()])
        let settings = SettingsModel(app)
        let details = SettingsModel(app)
        await details.leaveOut(paths: ["\(mac.home)/Projects"])
        #expect(settings.leftOut.contains("\(mac.home)/Projects"))
    }

    /// The app reads the settings again and again, so one read can have begun before a change and end after it.
    @Test func aSwitchDoesNotJumpBack() async throws {
        let app = try await app([DemoData.disk()])
        let model = SettingsModel(app)
        await backend.holdNextReader()
        let early = Task { await app.refresh() }
        while await !backend.isHoldingReader { await Task.yield() }
        await model.setOpensAtLogin(false)
        #expect(!model.opensAtLogin && !model.isBusy)
        await backend.releaseReader()
        await early.value
        #expect(!model.opensAtLogin)
    }

    @Test func theSizeLimitIsOnlyForServersAndIsChanged() async throws {
        let app = try await app([DemoData.disk(), DemoData.server(sizeLimit: nil)])
        #expect(!DestinationSettings(app.destinations[0], in: app).needsSizeLimit)
        let model = DestinationSettings(app.destinations[1], in: app)
        #expect(model.needsSizeLimit && model.sizeLimit == nil)
        model.editSizeLimit()
        #expect(!model.canSaveSizeLimit)
        while model.isMeasuring { await Task.yield() }
        #expect(model.newSizeLimit?.gigabytes == "5")
        await model.saveSizeLimit()
        #expect(model.sizeLimit == 5_000_000_000 && model.newSizeLimit == nil)
        #expect(
            await backend.configuration?.destinations.map(\.sizeLimit) == [nil, 5_000_000_000])

        // The one in force is not replaced by a suggestion.
        await backend.set(filesSize: 6_000_000_000)
        model.editSizeLimit()
        while model.isMeasuring { await Task.yield() }
        #expect(model.newSizeLimit?.gigabytes == "5" && model.newSizeLimit?.isTooLow == true)
        await backend.set(isFailing: true)
        await model.saveSizeLimit()
        #expect(model.problem == "It did not work." && model.newSizeLimit != nil)
        #expect(model.sizeLimit == 5_000_000_000)
        model.closeSizeLimit()
        #expect(model.newSizeLimit == nil && model.problem == nil)
    }

    /// The window with missed files can leave one out while the settings are open.
    @Test func theLimitIsSuggestedForWhatIsBackedUpNow() async throws {
        let app = try await app([DemoData.server(sizeLimit: 1)])
        let model = DestinationSettings(app.one, in: app)
        let changed = Selection(parts: [.appData])
        try await backend.change(changed)
        model.editSizeLimit()
        while model.isMeasuring { await Task.yield() }
        #expect(await backend.calls.last == .filesSize(changed))
    }

    @Test func theNameInTheLogIsShown() async throws {
        let app = try await app(DemoData.destinations(2))
        for (destination, kind) in zip(app.destinations, ["Disk", "Server"]) {
            let line = LogEvent.checkStarted.line(
                at: .now, in: .current,
                location: LogLocation(id: destination.id, destination.saved.destination))
            #expect(destination.nameInLog.hasPrefix("\(kind) "))
            #expect(line.contains("  \(destination.nameInLog): "))
        }
    }

    @Test func aLimitCanBeSavedWhileTheFilesAreMeasured() async throws {
        let app = try await app([DemoData.server(sizeLimit: nil)])
        await backend.set(isMeasuringForEver: true)
        let model = DestinationSettings(app.one, in: app)
        model.editSizeLimit()
        model.newSizeLimit?.gigabytes = "300"
        #expect(model.isMeasuring && model.canSaveSizeLimit)
        await model.saveSizeLimit()
        #expect(model.sizeLimit == 300_000_000_000 && !model.isMeasuring && model.problem == nil)
    }

    @Test func pastedKeysMayHaveSpacesAround() async throws {
        let app = try await app([DemoData.disk(), DemoData.cloud()])
        let model = DestinationSettings(app.destinations[1], in: app)
        model.isEnteringLogin = true
        model.s3KeyID = " \n"
        model.s3Secret = "secret\n"
        #expect(!model.canSaveLogin)
        model.s3KeyID = " id "
        await model.saveLogin()
        let keys = S3Keys(id: "id", secret: "secret")
        // Only there, and the saved recovery key stays.
        #expect(await backend.calls == [.enterKeysAgain(nil, keys), .backUpNow])
        #expect(await backend.calls(for: app.destinations[0].id).isEmpty)
        #expect(!model.isEnteringLogin && model.s3KeyID.isEmpty && model.s3Secret.isEmpty)
    }

    @Test func theKeyIsCopiedAsASecret() async throws {
        let app = try await app([DemoData.disk()])
        let model = DestinationSettings(app.one, in: app)
        model.copyKey()
        #expect(mac.secrets.isEmpty)
        await model.showSheet()
        model.copyKey()
        #expect(mac.secrets == [backend.key.text] && mac.copied.isEmpty)
        #expect(model.sheet != nil)
    }

    /// If macOS lets the app read neither, each alone could not be tried.
    @Test func bothLostKeysAreEnteredTogether() async throws {
        let app = try await app([DemoData.cloud()])
        let model = DestinationSettings(app.one, in: app)
        model.isEnteringLogin = true
        (model.s3KeyID, model.s3Secret, model.typedKey) = ("id", "secret", backend.key.text)
        await model.saveLogin()
        let keys = S3Keys(id: "id", secret: "secret")
        #expect(await backend.calls == [.enterKeysAgain(backend.key, keys), .backUpNow])
        #expect(model.typedKey.isEmpty)
    }

    /// Otherwise the menu would go on asking for the key until the next hour.
    @Test func afterTheKeyWasEnteredAgainABackupStartsEverywhere() async throws {
        let app = try await app(DemoData.destinations(3))
        #expect(app.needsAttention)
        let ids = app.destinations.map(\.id)
        let model = SettingsModel(app)
        model.isEnteringKey = true
        model.typedKey = backend.key.text
        await backend.set(failing: Set(ids))
        await model.saveKey()
        #expect(model.problem == "It did not work." && model.isEnteringKey)
        #expect(await backend.calls.count == 3)
        // One that can be reached is enough, because the key is the same.
        await backend.set(failing: [ids[0]])
        await model.saveKey()
        #expect(model.problem == nil && !model.isEnteringKey && model.typedKey.isEmpty)
        let entered = TestBackend.Call.enterKeysAgain(backend.key, nil)
        #expect(await backend.calls(for: ids[0]) == [entered, entered, .backUpNow])
        #expect(await backend.calls(for: ids[1]) == [entered, entered, .backUpNow])
        #expect(await backend.calls(for: ids[2]) == [entered, .backUpNow])
    }

    @Test func theDetailsFollowTheChoiceAndTheList() async throws {
        let app = try await app(DemoData.destinations(3))
        let choice = DestinationChoice()
        choice.update(app)
        #expect(choice.settings == nil)
        choice.id = app.destinations[1].id
        choice.update(app)
        #expect(choice.settings?.destination === app.destinations[1])
        await app.remove(app.destinations[1])
        choice.update(app)
        #expect(choice.settings == nil && choice.id == nil)
        // The only one needs no click.
        await app.remove(app.destinations[0])
        choice.update(app)
        #expect(choice.settings?.destination === app.one && choice.id == app.one.id)
    }

    @Test func theBuiltInListNamesEverything() {
        let model = SettingsModel(AppModel(backend: backend, mac: mac))
        let paths = model.builtIn.flatMap(\.paths)
        #expect(paths.count == DefaultExclusion.all(home: mac.home).count)
        #expect(paths.contains("~/.Trash"))
    }
}

@MainActor
struct RestoreModelTests {
    private let backend = TestBackend()
    private let mac = TestMac()
    private let place = URL(filePath: "/Users/anna/Desktop", directoryHint: .isDirectory)

    private func model() async -> RestoreModel {
        let model = RestoreModel(
            backups: backend, mac: mac, clock: { Date(timeIntervalSince1970: 1_800_000_000) })
        await model.load()
        return model
    }

    @Test func opensTheNewestBackupInTheHomeFolder() async {
        let model = await model()
        #expect(model.snapshot?.id == "demo-0")
        #expect(model.trail == [mac.home])
        await model.open(folder: "\(mac.home)/Documents/Letters")
        #expect(
            model.trail == [mac.home, "\(mac.home)/Documents", "\(mac.home)/Documents/Letters"])
        // Another backup opens in the same place.
        if let other = model.snapshots?[1] { await model.open(other) }
        #expect(model.snapshot?.id == "demo-1" && model.trail.count == 3)
    }

    @Test func restoresIntoANewFolder() async throws {
        let model = await model()
        #expect(model.toRestore == [mac.home])
        model.selected = ["\(mac.home)/Music"]
        await model.restore(model.toRestore, from: try #require(model.snapshot), into: place)
        guard case .done(.complete, let folder) = model.work else {
            Issue.record("\(model.work)")
            return
        }
        #expect(folder.deletingLastPathComponent().path == place.path)
        #expect(folder.lastPathComponent.hasPrefix("Restored by Backfetch 2027-01-15 at "))
        #expect(await backend.calls == [.restore(["\(mac.home)/Music"], "demo-0", folder)])
    }

    @Test func finderShowsTheRestoredItemsThemselves() async throws {
        let place = FileManager.default.temporaryDirectory
            .appending(path: "backfetch-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: place) }
        let model = await model()
        let paths = ["\(mac.home)/Music", "\(mac.home)/gone"]
        await model.restore(paths, from: try #require(model.snapshot), into: place)
        guard case .done(_, let folder) = model.work else {
            Issue.record("\(model.work)")
            return
        }
        model.showInFinder(folder)
        #expect(mac.inFinder == [folder])
        let music = folder.path + paths[0]
        try FileManager.default.createDirectory(
            atPath: music, withIntermediateDirectories: true)
        model.showInFinder(folder)
        #expect(mac.inFinder.map(\.path) == [music])
    }

    @Test func aFailedRestoreIsReported() async throws {
        let model = await model()
        await backend.set(.failure(.init()))
        await model.restore([mac.home], from: try #require(model.snapshot), into: place)
        #expect(model.work == .failed("It did not work.", nil))
        model.closeResult()
        #expect(model.work == .none)
    }

    /// The message names it, and the files in it take up the space that is missing.
    @Test func aRestoreThatDidNotFitShowsWhatIsThere() async throws {
        let model = await model()
        let snapshot = try #require(model.snapshot)
        let partial = place.appending(path: "a (not finished)", directoryHint: .isDirectory)
        for folder in [partial, nil] {
            let error = RestoreError.notEnoughSpace(
                missing: 1_000_000_000, isOnThisMac: false, folder: folder)
            await backend.failToRestore(error)
            await model.restore([mac.home], from: snapshot, into: place)
            guard case .failed(let reason, let shown) = model.work else {
                Issue.record("\(model.work)")
                return
            }
            #expect(shown == folder)
            #expect(reason.words.contains("Nothing was restored") == (folder == nil))
        }
    }

    /// Without the window, only the notification can say it.
    @Test func theNotificationSaysWhatTheWindowSaysAboutAnIncompleteBackup() async throws {
        let model = await model()
        let incomplete = try #require(model.snapshots?.first { !$0.isComplete })
        func notice() async -> String? {
            mac.notices = []
            model.isWindowClosed = true
            await model.restore([mac.home], from: incomplete, into: place)
            return mac.notices.first?.text
        }
        await model.open(incomplete)
        #expect(try #require(await notice()).contains("this backup is incomplete"))

        let image = BackedUpItem(
            path: "\(mac.home)/a.dmg", kind: .file, size: 50_000_000, modified: Date())
        let versions = VersionsModel(
            path: image.path, backups: backend, snapshots: [], explain: { Explanation($0) },
            search: .done(
                FileVersions(versions: [.init(file: image, snapshot: incomplete)], unsearched: 0)))
        versions.selected = incomplete.id
        model.versions = versions
        #expect(try #require(await notice()).contains("may be unusable"))
        versions.selected = nil
        #expect(try #require(await notice()).hasSuffix("”."))
    }

    /// Whoever stops a restore early must not be sent to a folder that does not exist.
    @Test func aStoppedRestoreOnlyNamesAFolderThatIsThere() async throws {
        let place = FileManager.default.temporaryDirectory
            .appending(path: "backfetch-test-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: place) }
        let model = await model()
        let snapshot = try #require(model.snapshot)
        await model.restore([mac.home], from: snapshot, into: place)
        // The clock stands still here, so the next one gets the same name.
        guard case .done(_, let folder) = model.work else {
            Issue.record("\(model.work)")
            return
        }
        let unfinished = RestoreResult.unfinished(folder)
        for expected in [nil, unfinished] {
            if let expected {
                try FileManager.default.createDirectory(
                    at: expected, withIntermediateDirectories: true)
            }
            await backend.set(isRestoringForEver: true)
            let work = Task { await model.restore([mac.home], from: snapshot, into: place) }
            while !model.isRunning { await Task.yield() }
            work.cancel()
            await work.value
            #expect(model.work == .stopped(expected))
        }
    }

    @Test func aDamagedBackupDoesNotHideTheOthers() async {
        await backend.damageABackup()
        let model = await model()
        #expect(model.listProblem?.words.contains("cannot be read") == true && model.problem == nil)
        #expect(model.snapshots?.isEmpty == false && model.items?.isEmpty == false)
    }

    /// Its home folder has another name.
    @Test func showsThePathsOfAnotherMacInTheSameWay() async {
        let model = RestoreModel(backups: backend, mac: TestMac(home: "/Users/otto"))
        await model.load()
        #expect(model.name(of: model.folder) == "Home folder")
        #expect(
            model.short("\(DemoData.home)/Library/Mobile Documents/com~apple~CloudDocs/a")
                == "iCloud Drive/a")
    }

    @Test func aRestoreFromAnIncompleteBackupIsMarked() async throws {
        let model = await model()
        await model.restore([mac.home], from: try #require(model.snapshot), into: place)
        #expect(!model.isFromIncompleteBackup)
        model.closeResult()
        await model.open(try #require(model.snapshots?[1]))
        await model.restore([mac.home], from: try #require(model.snapshot), into: place)
        #expect(model.isFromIncompleteBackup)
    }

    @Test func restoresOneOfAllVersionsOfAFile() async throws {
        let model = await model()
        let file = "\(mac.home)/Shopping list.txt"
        #expect(!model.canShowVersions)
        model.selected = ["\(mac.home)/Music"]
        #expect(!model.canShowVersions)
        model.selected = ["\(mac.home)/Music", file]
        #expect(!model.canShowVersions)
        model.selected = [file]
        model.showVersions()
        let versions = try #require(model.versions)
        await versions.load()
        #expect(versions.version == nil)
        model.pickPlaceAndRestoreVersion()
        #expect(model.work == .none)

        versions.selected = "demo-1"
        model.pickPlaceAndRestoreVersion()
        while model.isRunning || model.work == .none { await Task.yield() }
        guard case .done(.complete, let folder) = model.work else {
            Issue.record("\(model.work)")
            return
        }
        #expect(await backend.calls == [.restore([file], "demo-1", folder)])
        // The backup is incomplete, but the file is not missing.
        #expect(!model.isFromIncompleteBackup)
        model.closeResult()
        #expect(model.versions === versions)
        model.closeVersions()
        #expect(model.versions == nil && model.selected == [file])
    }

    @Test func aFailedSearchForVersionsCanBeRepeated() async throws {
        let model = await model()
        model.selected = ["\(mac.home)/Shopping list.txt"]
        await backend.set(isFailing: true)
        model.showVersions()
        let versions = try #require(model.versions)
        await versions.load()
        #expect(versions.search == .failed("It did not work."))
        await backend.set(isFailing: false)
        versions.tryAgain()
        await versions.load()
        guard case .done(let found) = versions.search else {
            Issue.record("\(versions.search)")
            return
        }
        #expect(found.versions.map(\.snapshot.id).first == "demo-0")
    }

    @Test func anIncompleteRestoreIsNotCalledComplete() async throws {
        let model = await model()
        let result = RestoreResult.incomplete(missed: [], reason: "Something is missing.")
        await backend.set(.success(result))
        await model.restore([mac.home], from: try #require(model.snapshot), into: place)
        guard case .done(result, let folder) = model.work else {
            Issue.record("\(model.work)")
            return
        }
        #expect(folder.lastPathComponent.hasSuffix(" (incomplete)"))
        // A damaged file is there, and looks right.
        #expect(model.work.title == "Some files are missing or damaged")
    }
}
