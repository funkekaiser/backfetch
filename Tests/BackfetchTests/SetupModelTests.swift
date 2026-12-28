import BackfetchCore
import Foundation
import Testing

@testable import Backfetch

@MainActor
struct SetupModelTests {
    private let backend = TestBackend()
    private let mac = TestMac()

    private func model(at step: SetupModel.Step) async -> SetupModel {
        let model = SetupModel(backend: backend, mac: mac)
        model.pickFolder()
        while model.step != step {
            if model.step == .folders { await model.askForFolders() }
            let before = model.step
            await model.next()
            guard model.step != before else {
                Issue.record("Setup is stuck at \(before)")
                break
            }
        }
        return model
    }

    private func typeKey(into model: SetupModel) {
        let groups = backend.key.text.split(separator: "-").map(String.init)
        for number in model.groups { model.typed[number] = groups[number - 1] }
    }

    @Test func theStepsComeInThisOrder() async {
        let model = await model(at: .check)
        #expect(await backend.calls == [.prepare, .askForFolders, .recoverySheet])
        typeKey(into: model)
        let typed = model.typed
        await model.next()
        #expect(model.step == .done)
        #expect(await backend.calls.last == .finishSetup(typed, Selection()))
        #expect(mac.opensAtLogin && mac.isAskedToNotify)
    }

    @Test func noBackupStartsBeforeTheKeyIsChecked() async {
        let model = await model(at: .check)
        // Nothing typed, or not all.
        await model.next()
        typeKey(into: model)
        model.typed[model.groups[1]] = ""
        await model.next()
        #expect(await backend.calls.count == 3)

        // A wrong group.
        typeKey(into: model)
        model.typed[model.groups[1]] = "0000"
        await model.next()
        #expect(model.step == .check)
        #expect(model.problem?.contains("Group \(model.groups[1])") == true)
        #expect(!mac.opensAtLogin)

        typeKey(into: model)
        await model.next()
        #expect(model.step == .done)
    }

    @Test func aStepThatFailsIsNotLeft() async {
        await backend.set(isFailing: true)
        let model = SetupModel(backend: backend, mac: mac)
        #expect(!model.canContinue)
        model.pickFolder()
        await model.next()
        #expect(model.step == .destination)
        #expect(model.problem == "It did not work.")
        #expect(!model.isBusy)
    }

    @Test(arguments: [FolderAccess.Answer.refused, .unanswered])
    func aFolderThatCannotBeOpenedHasToBeAllowedOrLeftOut(answer: FolderAccess.Answer) async {
        let model = await model(at: .folders)
        let blocked = FolderAccess(path: "\(mac.home)/Music", answer: answer)
        await backend.set(access: [.init(path: "\(mac.home)/Desktop", answer: .allowed), blocked])
        #expect(!model.canContinue)
        await model.askForFolders()
        #expect(model.blocked == [blocked])
        #expect(!model.canContinue)
        model.leaveOut(blocked)
        #expect(model.canContinue)
        #expect(model.selection.leftOut == [blocked.path])
    }

    @Test func anotherChoiceOfFilesAsksForTheFoldersAgain() async {
        let model = await model(at: .folders)
        await model.askForFolders()
        await model.back()
        model.scope = .everything
        await model.next()
        #expect(model.step == .folders && !model.canContinue)
    }

    @Test func theKeyDoesNotStayAfterPrinting() async {
        let model = await model(at: .sheet)
        #expect(model.sheet?.key == backend.key)
        mac.doesPrint = false
        await model.printSheet()
        #expect(model.step == .sheet)
        mac.doesPrint = true
        await model.printSheet()
        #expect(model.step == .check && model.sheet == nil)
        // It can be printed again.
        await model.back()
        #expect(model.step == .sheet && model.sheet != nil)
        model.cancel()
        #expect(model.sheet == nil)
    }

    @Test func theKeyIsCopiedAsASecret() async {
        let model = await model(at: .sheet)
        model.copyKey()
        #expect(mac.secrets == [backend.key.text])
    }

    @Test func aServerHasToBeConfirmedAndEachNewOneAgain() async {
        let model = SetupModel(backend: backend, mac: mac)
        model.kind = .server
        model.server = ServerForm(host: " example.com ", port: "22", user: "anna", path: "backup")
        #expect(!model.canContinue)
        await model.connect()
        #expect(model.sshKeys != nil && !model.canContinue)
        model.isServerConfirmed = true
        #expect(model.canContinue)
        model.server.path = "other"
        #expect(model.canContinue)
        model.server.host = "example.org"
        #expect(model.sshKeys == nil && !model.canContinue)
    }
}
