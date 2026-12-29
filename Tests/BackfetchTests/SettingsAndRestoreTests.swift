import BackfetchCore
import Foundation
import Testing

@testable import Backfetch

@MainActor
struct SettingsModelTests {
    private let backend = TestBackend()
    private let mac = TestMac()

    @Test func leavesOutAllOrNothing() async throws {
        await backend.set(try DemoData.configuration())
        let model = SettingsModel(backend: backend, mac: mac)
        await model.load()
        let before = model.leftOut
        await model.leaveOut(paths: ["\(mac.home)/Projects", "/Volumes/Other"])
        #expect(model.leftOut == before)
        #expect(model.problem?.contains("/Volumes/Other") == true)
        #expect(await backend.calls.isEmpty)

        // Finder gives folders with a slash at the end.
        await model.leaveOut([URL(filePath: "\(mac.home)/Projects", directoryHint: .isDirectory)])
        #expect(model.leftOut == before + ["\(mac.home)/Projects"])
        #expect(model.problem == nil)
        await model.include(Set(before))
        #expect(model.leftOut == ["\(mac.home)/Projects"])
    }

    @Test func aChangeThatIsNotSavedIsNotShown() async throws {
        await backend.set(try DemoData.configuration())
        await backend.set(isFailing: true)
        let model = SettingsModel(backend: backend, mac: mac)
        await model.load()
        let before = model.leftOut
        await model.leaveOut(paths: ["\(mac.home)/Projects"])
        #expect(model.leftOut == before && model.problem == "It did not work.")
    }

    @Test func switchesBetweenMyFilesAndEverything() async throws {
        await backend.set(try DemoData.configuration())
        let model = SettingsModel(backend: backend, mac: mac)
        await model.load()
        let leftOut = model.leftOut
        #expect(model.scope == .myFiles)
        // In a folder that is left out, so it does not matter.
        let ignored = FolderAccess(path: "\(leftOut[0])/a", answer: .refused)
        await backend.set(access: [ignored])
        await model.setScope(.everything)
        #expect(model.scope == .everything && model.leftOut == leftOut && model.problem == nil)
        #expect(await backend.configuration?.selection?.scope == .everything)
        #expect(await backend.calls.last == .askForFolders)

        await backend.set(
            access: [ignored, .init(path: "\(mac.home)/Documents", answer: .refused)])
        await model.setScope(.myFiles)
        #expect(model.scope == .myFiles)
        #expect(model.problem?.contains("“~/Documents”") == true)

        await backend.set(isWaitingForAnswer: true)
        let change = Task { await model.setScope(.everything) }
        while !model.isAskingForFolders { await Task.yield() }
        while await backend.calls.count < 6 { await Task.yield() }
        model.stopAsking()
        await change.value
        #expect(model.scope == .everything && model.problem == nil && !model.isBusy)
    }

    @Test func aChoiceThatIsNotSavedIsNotShown() async throws {
        await backend.set(try DemoData.configuration())
        await backend.set(isFailing: true)
        let model = SettingsModel(backend: backend, mac: mac)
        await model.load()
        await model.setScope(.everything)
        #expect(model.scope == .myFiles && model.problem == "It did not work.")
        await model.setOpensAtLogin(false)
        #expect(model.opensAtLogin && model.problem == "It did not work.")
        await backend.set(isFailing: false)
        await model.setOpensAtLogin(false)
        #expect(!model.opensAtLogin && model.problem == nil)
        #expect(await backend.configuration?.opensAtLogin == false)
    }

    @Test func theSizeLimitIsOnlyForServersAndIsChanged() async throws {
        await backend.set(try DemoData.configuration())
        let model = SettingsModel(backend: backend, mac: mac)
        #expect(!model.needsSizeLimit)
        await model.load()
        #expect(!model.needsSizeLimit)

        await backend.set(try DemoData.onServer(sizeLimit: nil))
        await model.load()
        #expect(model.needsSizeLimit && model.sizeLimit == nil)
        model.editSizeLimit()
        #expect(!model.canSaveSizeLimit)
        while model.isMeasuring { await Task.yield() }
        #expect(model.newSizeLimit?.gigabytes == "5")
        await model.saveSizeLimit()
        #expect(model.sizeLimit == 5_000_000_000 && model.newSizeLimit == nil)
        #expect(await backend.configuration?.sizeLimit == 5_000_000_000)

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
        await backend.set(try DemoData.onServer(sizeLimit: 1))
        let model = SettingsModel(backend: backend, mac: mac)
        await model.load()
        let changed = Selection(scope: .everything)
        try await backend.change(changed)
        model.editSizeLimit()
        while model.isMeasuring { await Task.yield() }
        #expect(await backend.calls.last == .filesSize(changed))
    }

    @Test func aLimitCanBeSavedWhileTheFilesAreMeasured() async throws {
        await backend.set(try DemoData.onServer(sizeLimit: nil))
        await backend.set(isMeasuringForEver: true)
        let model = SettingsModel(backend: backend, mac: mac)
        await model.load()
        model.editSizeLimit()
        model.newSizeLimit?.gigabytes = "300"
        #expect(model.isMeasuring && model.canSaveSizeLimit)
        await model.saveSizeLimit()
        #expect(model.sizeLimit == 300_000_000_000 && !model.isMeasuring && model.problem == nil)
    }

    @Test func pastedKeysMayHaveSpacesAround() async throws {
        let storage = try Destination.S3(
            endpoint: "https://s3.example.com", bucket: "backup", prefix: nil, region: "eu")
        await backend.set(
            Configuration(
                destination: .s3(storage), repositoryID: "a", host: "b", selection: Selection()))
        let model = SettingsModel(backend: backend, mac: mac)
        await model.load()
        model.isEnteringKeys = true
        model.typedKey = backend.key.text
        model.s3KeyID = " \n"
        model.s3Secret = "secret\n"
        #expect(!model.canSaveKeys)
        model.s3KeyID = " id "
        await model.saveKeys(for: AppModel(backend: backend, mac: mac))
        #expect(await backend.calls == [.enterKeysAgain(S3Keys(id: "id", secret: "secret"))])
        #expect(!model.isEnteringKeys && model.typedKey.isEmpty && model.s3Secret.isEmpty)
    }

    /// Otherwise the menu would go on asking for the key until the next hour.
    @Test func afterTheKeyWasEnteredAgainABackupStarts() async throws {
        await backend.set(try DemoData.configuration())
        await backend.set(.idle(.after((.now - 60, .failed(reason: "No key.")))))
        let app = AppModel(backend: backend, mac: mac)
        await app.refresh()
        #expect(app.needsAttention)
        let model = SettingsModel(backend: backend, mac: mac)
        await model.load()
        model.isEnteringKeys = true
        model.typedKey = backend.key.text
        await backend.set(isFailing: true)
        await model.saveKeys(for: app)
        #expect(model.problem != nil)
        await backend.set(isFailing: false)
        await model.saveKeys(for: app)
        let entered = TestBackend.Call.enterKeysAgain(nil)
        #expect(await backend.calls == [entered, entered, .backUpNow])
        #expect(app.title == "Starting")
    }

    @Test func theBuiltInListNamesEverything() {
        let model = SettingsModel(backend: backend, mac: mac)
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
        #expect(model.work == .failed("It did not work."))
        model.closeResult()
        #expect(model.work == .none)
    }

    @Test func aDamagedBackupDoesNotHideTheOthers() async {
        await backend.damageABackup()
        let model = await model()
        #expect(model.listProblem?.contains("damaged") == true && model.problem == nil)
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
        guard case .done(result, _) = model.work else {
            Issue.record("\(model.work)")
            return
        }
    }
}
