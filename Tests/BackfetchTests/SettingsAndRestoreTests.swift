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
        await model.saveKeys()
        #expect(await backend.calls == [.enterKeysAgain(S3Keys(id: "id", secret: "secret"))])
        #expect(!model.isEnteringKeys && model.typedKey.isEmpty && model.s3Secret.isEmpty)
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
            backend: backend, mac: mac, clock: { Date(timeIntervalSince1970: 1_800_000_000) })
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

    @Test func aFailedRestoreIsReported() async throws {
        let model = await model()
        await backend.set(.failure(.init()))
        await model.restore([mac.home], from: try #require(model.snapshot), into: place)
        #expect(model.work == .failed("It did not work."))
        // Also if the window was closed meanwhile.
        model.windowOpened()
        #expect(model.work == .failed("It did not work."))
        model.closeResult()
        #expect(model.work == .none)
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
