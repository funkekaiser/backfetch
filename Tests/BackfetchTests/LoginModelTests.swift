import BackfetchCore
import Foundation
import Testing

@testable import Backfetch

@MainActor
struct LoginModelTests {
    private let backend = TestBackend()
    private let mac = TestMac()

    private func open(_ destination: SavedDestination) async throws -> (
        DestinationSettings, LoginModel
    ) {
        await backend.set(try .madeUp([try DemoData.disk(), destination]))
        await backend.set(.idle(Status()))
        let app = AppModel(backend: backend, mac: mac)
        await app.refresh()
        let settings = DestinationSettings(try #require(app.destinations.last), in: app)
        settings.editLogin()
        return (settings, try #require(settings.login))
    }

    private var hostKey: SSHHostKey { get throws { try DemoData.hostKey() } }

    private func server(
        _ host: String, port: Int = 22, user: String = "anna", key: SSHHostKey? = nil
    ) throws -> NewLogin {
        .sftp(
            try .init(
                user: user, host: host, port: port, path: "backups/mac",
                hostKey: key ?? hostKey))
    }

    @Test func pastedKeysMayHaveSpacesAround() async throws {
        let (settings, model) = try await open(DemoData.cloud())
        model.s3KeyID = " \n"
        model.s3Secret = "secret\n"
        #expect(!model.canSave)
        model.s3KeyID = " id "
        await model.save()
        let keys = NewLogin.s3(S3Keys(id: "id", secret: "secret"))
        // Only there, and the saved recovery key stays.
        #expect(await backend.calls == [.changeLogin(keys, nil), .backUpNow])
        #expect(await backend.calls(for: settings.id).count == 2)
        #expect(settings.login == nil && model.s3KeyID.isEmpty && model.s3Secret.isEmpty)
    }

    /// If macOS lets the app read neither, each alone could not be tried.
    @Test func bothLostKeysAreEnteredTogether() async throws {
        let (_, model) = try await open(DemoData.cloud())
        (model.s3KeyID, model.s3Secret, model.typedKey) = ("id", "secret", backend.key.text)
        await model.save()
        let keys = NewLogin.s3(S3Keys(id: "id", secret: "secret"))
        #expect(await backend.calls == [.changeLogin(keys, backend.key), .backUpNow])
        #expect(model.typedKey.isEmpty)
    }

    @Test func aServerWithTheSameKeyNeedsNoQuestion() async throws {
        let (settings, model) = try await open(DemoData.server())
        #expect(
            model.server
                == ServerForm(
                    host: "backup.example.com", port: "22", user: "anna", path: "backups/mac"))
        model.server.host = " new.example.com "
        model.server.port = "2222"
        await model.save()
        #expect(model.newServerKey == nil && model.problem == nil)
        #expect(
            await backend.calls == [
                .changeLogin(try server("new.example.com", port: 2222), nil), .backUpNow,
            ])
        // The sheet that was printed leads to the old server.
        #expect(model.isSheetOutdated && settings.login === model)
        #expect(settings.destination.name == "new.example.com")
        model.close()
        #expect(settings.login == nil)
    }

    @Test func anotherHostKeyHasToBeConfirmed() async throws {
        let (_, model) = try await open(DemoData.server())
        let other = try DemoData.hostKey(8)
        model.server.host = DemoData.otherServer
        await model.save()
        #expect(model.newServerKey == other && !model.isBusy && !model.canSave)
        await model.save()
        #expect(await backend.calls.isEmpty)
        // It was that of another server.
        model.isServerConfirmed = true
        model.server.port = "23"
        #expect(model.newServerKey == nil && !model.isServerConfirmed)
        await model.save()
        #expect(model.newServerKey == other && !model.isServerConfirmed)
        model.isServerConfirmed = true
        await model.save()
        #expect(
            await backend.calls == [
                .changeLogin(try server(DemoData.otherServer, port: 23, key: other), nil),
                .backUpNow,
            ])
    }

    /// It can change once more after the user has confirmed one.
    @Test func eachNewHostKeyHasToBeConfirmed() async throws {
        let (_, model) = try await open(DemoData.server())
        for number in [8, 9] as [UInt8] {
            await backend.set(hostKey: try DemoData.hostKey(number))
            await model.save()
            #expect(try model.newServerKey == DemoData.hostKey(number) && !model.canSave)
            model.isServerConfirmed = true
        }
        // The server has its old one again.
        await backend.set(hostKey: try hostKey)
        await model.save()
        #expect(
            await backend.calls == [
                .changeLogin(try server("backup.example.com"), nil), .backUpNow,
            ])
    }

    @Test func turnedOffNoBackupIsPromised() async throws {
        let (settings, model) = try await open(DemoData.cloud())
        #expect(model.whatHappens.contains("a backup starts"))
        await backend.set(.turnedOff(Status()))
        await settings.destination.refresh()
        #expect(!model.whatHappens.contains("a backup starts"))
        (model.s3KeyID, model.s3Secret) = ("id", "secret")
        await model.save()
        #expect(await backend.calls.count == 1)
    }

    /// An error can also come after the new login counts.
    @Test func saysThatTheOldLoginIsSavedOnlyIfItIs() async throws {
        let (settings, model) = try await open(DemoData.server())
        await backend.set(failing: [settings.id])
        await model.save()
        #expect(model.problem != nil && model.isNewLoginUnsaved)
        model.server.user = "berta"
        guard case .sftp(let new) = try server("backup.example.com", user: "berta") else { return }
        var changed = try #require(await backend.configuration)
        changed.changeLogin(of: settings.id, to: .sftp(new), isInSecondPlace: false)
        await backend.set(changed)
        await model.save()
        #expect(model.problem != nil && !model.isNewLoginUnsaved)
        await backend.set(cannotReadSettings: true)
        await model.save()
        #expect(model.problem != nil && !model.isNewLoginUnsaved)
    }

    @Test func theSheetStaysRightIfNothingOnItHasChanged() async throws {
        let (settings, model) = try await open(DemoData.server())
        await model.save()
        #expect(
            await backend.calls == [
                .changeLogin(try server("backup.example.com"), nil), .backUpNow,
            ])
        #expect(!model.isSheetOutdated && settings.login == nil)
    }

    @Test func aFailureIsShownAndNothingElseHappens() async throws {
        let (settings, model) = try await open(DemoData.server())
        model.server.port = "x"
        await model.save()
        #expect(model.problem?.words.contains("The port must be a number") == true)
        #expect(await backend.calls.isEmpty)
        model.server.port = "22"
        await backend.set(failing: [settings.id])
        await model.save()
        #expect(model.problem == "It did not work." && !model.isBusy && settings.login === model)
        #expect(await !backend.calls.contains(.backUpNow))
    }

    @Test func cancelEndsTheTry() async throws {
        let (settings, model) = try await open(DemoData.cloud())
        await backend.set(isTryingLoginForEver: true)
        (model.s3KeyID, model.s3Secret) = ("id", "secret")
        model.start()
        while await backend.calls.isEmpty { await Task.yield() }
        #expect(model.isBusy && !model.canSave)
        model.close()
        #expect(settings.login == nil && model.s3Secret.isEmpty)
        while model.isBusy { await Task.yield() }
        #expect(model.problem == nil)
        #expect(await !backend.calls.contains(.backUpNow))
    }

    /// Otherwise nobody would know that the printed sheet is wrong now.
    @Test func cancelledTooLateTheNoticeComesAllTheSame() async throws {
        let (settings, model) = try await open(DemoData.server())
        await backend.set(isSavingLogin: true)
        model.server.user = "berta"
        model.start()
        while await backend.calls.isEmpty { await Task.yield() }
        model.close()
        #expect(settings.login == nil)
        await backend.set(isSavingLogin: false)
        while await !backend.calls.contains(.backUpNow) { await Task.yield() }
        #expect(settings.login === model && model.isSheetOutdated && !model.isBusy)
    }

    @Test func theSSHKeyIsShownAndCopied() async throws {
        let (_, model) = try await open(DemoData.server())
        model.copyOurKey()
        #expect(mac.copied.isEmpty)
        await model.loadOurKey()
        #expect(model.ourKey == "ssh-ed25519 ours")
        model.copyOurKey()
        #expect(mac.copied == ["ssh-ed25519 ours"] && mac.secrets.isEmpty)
    }
}
