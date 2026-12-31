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
            let before = model.step
            if before == .folders { await model.askForFolders() } else { await model.next() }
            guard model.step != before else {
                Issue.record("Setup is stuck at \(before)")
                break
            }
        }
        return model
    }

    private func typeKey(into model: SetupModel) {
        for number in model.groups { model.typed[number] = backend.key.groups[number - 1] }
    }

    @Test func theStepsComeInThisOrder() async {
        let model = await model(at: .check)
        #expect(
            await backend.calls == [
                .prepare(.folder(URL(filePath: "/Volumes/Disk/Backfetch/"))), .askForFolders,
                .filesSize(Selection()), .newRecoverySheet,
            ])
        typeKey(into: model)
        let typed = model.typed
        await model.next()
        #expect(model.step == .done)
        #expect(await backend.calls.last == .finishSetup(typed, Selection(), sizeLimit: nil))
        #expect(model.problem == nil && mac.isAskedToNotify)
    }

    /// Only a disk is backed up on a hotspot too, unless the user asks for more.
    @Test func setupSaysThatTheFirstBackupCanWaitForWiFi() {
        let model = SetupModel(backend: backend, mac: mac)
        for kind in SetupModel.Kind.allCases {
            model.kind = kind
            #expect(
                model.firstBackupText.contains("only starts once you are on Wi-Fi")
                    == (kind != .disk))
            #expect(model.firstBackupText.contains("backup disk connected") == (kind == .disk))
        }
    }

    /// What all destinations share is only asked once.
    @Test func aFurtherDestinationBacksUpTheSameFiles() async throws {
        let settings = try BackupSettings.madeUp(DemoData.destinations(2))
        await backend.set(settings)
        let model = SetupModel(backend: backend, mac: mac, current: settings)
        #expect(model.isFurther && model.steps == [.destination, .space, .sheet, .check, .done])
        model.pickFolder()
        await model.next()
        #expect(model.step == .sheet)
        await model.back()
        #expect(model.step == .space && model.sheet == nil)
        await model.back()
        #expect(model.step == .destination)
        for _ in 0..<2 { await model.next() }
        typeKey(into: model)
        let typed = model.typed
        await model.next()
        #expect(model.step == .done)
        #expect(await !backend.calls.contains(.askForFolders))
        let selection = try #require(settings.selection)
        #expect(await backend.calls.last == .finishSetup(typed, selection, sizeLimit: nil))
    }

    /// All were removed. The settings are still there.
    @Test func afterTheLastWasRemovedNothingIsAskedAgain() async throws {
        let settings = try BackupSettings.madeUp([])
        await backend.set(settings)
        let model = SetupModel(backend: backend, mac: mac, current: settings)
        #expect(!model.isFurther && !model.steps.contains(.files))
        #expect(model.selection == settings.selection)
    }

    /// The app looks healthy with the new one alone.
    @Test func afterDamagedSettingsTheOthersAreNotForgotten() async {
        #expect(DamagedSettings().description.contains("add each of them again"))
        let model = SetupModel(backend: backend, mac: mac, isAfterDamage: true)
        #expect(model.reminder?.contains("add each of the others again") == true)
        #expect(SetupModel(backend: backend, mac: mac).reminder == nil)
    }

    @Test func noBackupStartsBeforeTheKeyIsChecked() async {
        let model = await model(at: .check)
        // Nothing typed, or not all.
        await model.next()
        typeKey(into: model)
        model.typed[model.groups[1]] = ""
        await model.next()
        #expect(await backend.calls.count == 4)

        // A wrong group.
        typeKey(into: model)
        model.typed[model.groups[1]] = "0000"
        await model.next()
        #expect(model.step == .check)
        #expect(model.problem?.words.contains("Group \(model.groups[1])") == true)
        #expect(!mac.isAskedToNotify)

        typeKey(into: model)
        await model.next()
        #expect(model.step == .done)
    }

    @Test func theCheckShowsAllGroupsButTheThree() async {
        let model = await model(at: .check)
        #expect(model.groups.count == 3)
        let shown = Set(1...RecoveryKey.groupCount).subtracting(model.groups)
        #expect(Set(model.shownGroups.keys) == shown)
        #expect(model.shownGroups.allSatisfy { $1 == backend.key.groups[$0 - 1] })
        // The same three are missing after another look at the sheet.
        for _ in 0..<2 { await model.back() }
        #expect(model.step == .space)
        for _ in 0..<2 { await model.next() }
        #expect(model.step == .check && Set(model.shownGroups.keys) == shown)

        typeKey(into: model)
        await model.next()
        #expect(model.step == .done && model.shownGroups.isEmpty)
        let closed = await self.model(at: .check)
        closed.cancel()
        #expect(closed.shownGroups.isEmpty)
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
        await model.leaveOut(blocked)
        #expect(model.canContinue)
        #expect(model.selection.leftOut == [blocked.path])
    }

    @Test func ifAllFoldersCanBeOpenedSetupGoesOnByItself() async {
        let model = await model(at: .folders)
        await model.askForFolders()
        #expect(model.step == .sheet && model.sheet != nil)
        // The steps can be seen again, and left in both directions.
        await model.back()
        #expect(model.step == .space && model.canContinue && model.canGoBack && !model.isBusy)
        await model.next()
        #expect(model.step == .sheet)
        for _ in 0..<2 { await model.back() }
        #expect(model.step == .folders && model.canContinue && model.canGoBack && !model.isBusy)
        await model.next()
        #expect(model.step == .sheet)
        for _ in 0..<3 { await model.back() }
        #expect(model.step == .files)
        await model.next()
        #expect(model.step == .folders && model.canContinue)
        #expect(await backend.calls.count { $0 == .askForFolders } == 1)
        // A folder that cannot be opened any more keeps setup there.
        await backend.set(access: [.init(path: "\(mac.home)/Music", answer: .refused)])
        await model.askForFolders()
        #expect(model.step == .folders && !model.canContinue)
    }

    @Test func ifTheFoldersCannotBeCheckedSetupDoesNotGoOn() async {
        let model = await model(at: .folders)
        await backend.set(isFailing: true)
        await model.askForFolders()
        #expect(model.step == .folders && model.problem == "It did not work.")
        await backend.set(isFailing: false)
        await model.askForFolders()
        #expect(model.step == .sheet && model.problem == nil)
    }

    @Test func anotherChoiceOfFilesAsksForTheFoldersAgain() async {
        let model = await model(at: .folders)
        await model.askForFolders()
        for _ in 0..<3 { await model.back() }
        #expect(model.step == .files)
        // What was left out stays left out.
        await model.leaveOut(paths: ["\(mac.home)/Movies"])
        model.includesAppData = true
        #expect(model.selection.leftOut == ["\(mac.home)/Movies"])
        await model.next()
        #expect(model.step == .folders && !model.canContinue)
    }

    /// Less is opened then, and what was refused in there is no gap any more.
    @Test func turningAppDataOffAsksNothing() async {
        let model = await model(at: .files)
        model.includesAppData = true
        await model.next()
        let mail = FolderAccess(path: "\(mac.home)/Library/Mail", answer: .refused)
        await backend.set(access: [mail])
        await model.askForFolders()
        #expect(model.step == .folders && model.blocked == [mail])
        await model.back()
        model.includesAppData = false
        await model.next()
        #expect(model.step == .folders && model.blocked.isEmpty && model.canContinue)
        await model.back()
        model.includesAppData = true
        await model.next()
        #expect(!model.canContinue)
    }

    /// macOS may open the app again after it has got Full Disk Access.
    @Test func aSetupThatBeginsAgainKeepsTheChoice() async {
        let first = await model(at: .files)
        #expect(first.selection == Selection())
        first.includesAppData = true
        await first.leaveOut(paths: [path("Movies")])
        // On this page, only "Continue" saves it.
        #expect(await backend.unfinishedChoice() == nil)
        let chosen = first.selection
        await first.next()

        let second = await model(at: .files)
        #expect(second.selection == chosen)
        // A change here is not undone by going back to the first page and on again.
        second.includesAppData = false
        await second.back()
        await second.next()
        #expect(second.step == .files && !second.includesAppData)
        #expect(second.selection.leftOut == chosen.leftOut)
        // Still asked for, although the choice was made before.
        await second.next()
        #expect(second.step == .folders && !second.canContinue)
    }

    /// That is the page on which macOS may open the app again.
    @Test func whatIsLeftOutOnThePageOfTheFoldersIsKeptToo() async {
        let first = await model(at: .files)
        first.includesAppData = true
        await first.leaveOut(paths: [path("Movies")])
        await first.next()
        let mail = FolderAccess(path: path("Library/Mail"), answer: .refused)
        await backend.set(access: [mail])
        await first.askForFolders()
        await first.leaveOut(mail)
        #expect(first.step == .folders && first.canContinue)

        let second = await model(at: .files)
        #expect(second.selection == first.selection)
        #expect(second.selection.leftOut.contains(mail.path))
    }

    /// Otherwise the backup would be smaller than what was chosen last.
    @Test func whatIsIncludedAgainOnThePageOfTheDiskIsKeptToo() async {
        let first = await modelWithASmallDisk()
        await first.leaveOut(paths: [path("Movies")])
        #expect(await backend.unfinishedChoice()?.leftOut == [path("Movies")])
        await first.include([path("Movies")])
        #expect(first.step == .space && first.selection == Selection())

        let second = await model(at: .files)
        #expect(second.selection == Selection())
    }

    @Test func ifTheChoiceCannotBeSavedSetupGoesOn() async {
        let model = await model(at: .files)
        await backend.set(isFailing: true)
        await model.next()
        #expect(model.step == .folders && model.problem == nil)
        await model.leaveOut(paths: [path("Movies")])
        #expect(model.selection.leftOut == [path("Movies")] && model.problem == nil)
    }

    /// The settings have it, whatever a file from before says.
    @Test func aFurtherDestinationIgnoresAnUnfinishedChoice() async throws {
        let settings = try BackupSettings.madeUp(DemoData.destinations(1))
        await backend.set(settings)
        await backend.set(unfinishedChoice: Selection(parts: [.appData]))
        let model = SetupModel(backend: backend, mac: mac, current: settings)
        model.pickFolder()
        await model.next()
        #expect(model.step == .sheet && model.selection == settings.selection)
    }

    @Test func theLastPageSaysWhatIsBackedUpAndWhatNot() async {
        let model = await model(at: .files)
        #expect(model.choiceText.hasPrefix("Backed up: files. Not backed up: app data. You can"))
        #expect(model.choiceText.contains("only in iCloud are not included yet"))
        await model.leaveOut(paths: ["\(mac.home)/Movies"])
        #expect(model.choiceText.contains("Not backed up: app data and what you left out."))
        model.includesAppData = true
        #expect(
            model.choiceText.hasPrefix(
                "Backed up: files and app data. Not backed up: what you left out. You can"))
        await model.include(["\(mac.home)/Movies"])
        #expect(model.choiceText.hasPrefix("Backed up: files and app data. You can"))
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

    @Test func suggestsAFolderOfItsOwn() async {
        let model = SetupModel(backend: backend, mac: mac)
        #expect(model.folder == nil && !model.canContinue)
        model.pickFolder()
        #expect(model.folder?.path == "/Volumes/Disk/Backfetch" && model.canContinue)
        model.folderName = " "
        #expect(!model.canContinue)
        for name in ["a/b", ".", ".."] {
            model.folderName = name
            await model.next()
            #expect(model.step == .destination && model.problem != nil)
        }
        #expect(await backend.calls.isEmpty)
        model.folderName = " My Mac "
        #expect(model.folder?.path == "/Volumes/Disk/My Mac" && model.problem == nil)
        await model.next()
        #expect(await backend.calls == [.prepare(.folder(URL(filePath: "/Volumes/Disk/My Mac/")))])
    }

    @Test func theQuestionsAboutFoldersCanBeCancelled() async {
        let model = await model(at: .folders)
        await backend.set(isWaitingForAnswer: true)
        #expect(!model.canStop)
        model.start { await $0.askForFolders() }
        while await !backend.calls.contains(.askForFolders) { await Task.yield() }
        #expect(model.canStop && model.isAskingForFolders)
        model.stop()
        while model.isBusy { await Task.yield() }
        #expect(!model.isAskingForFolders)
        #expect(model.step == .folders && model.problem == nil && !model.canContinue)
        await backend.set(isWaitingForAnswer: false)
        await model.askForFolders()
        #expect(model.step == .sheet)
    }

    /// Setup is finished then and cannot be done again.
    @Test func ifMacOSDoesNotStartTheBackupsSetupStillEndsAndSaysSo() async {
        await backend.set(jobProblem: TestBackend.Failure())
        var finished: [SetupModel.Finished] = []
        let model = SetupModel(
            backend: backend, mac: mac, onFinish: { finished.append($0) })
        model.pickFolder()
        for _ in 0..<2 { await model.next() }
        await model.askForFolders()
        await model.next()
        typeKey(into: model)
        model.start { await $0.next() }
        while !model.isBusy && model.step == .check { await Task.yield() }
        // Closing the window does not lose the message.
        model.cancel()
        while model.step != .done || finished.isEmpty { await Task.yield() }
        #expect(model.problem?.words.contains("nothing is being backed up there yet") == true)
        #expect(finished.map(\.jobProblem) == [model.problem])
    }

    @Test func opensAnExistingBackupInsteadOfSettingUp() async {
        var (chosen, opened) = (0, 0)
        let model = SetupModel(
            backend: backend, mac: mac, onChooseExisting: { chosen += 1 },
            onOpen: { _ in opened += 1 })
        model.pickFolder()
        model.chooseExisting(true)
        // Early enough to show the result of a restore before a key is typed.
        #expect(chosen == 1)
        // The place for new backups is not the folder of the old ones.
        #expect(model.place == nil && model.canGoBack)
        mac.folder = URL(filePath: "/Volumes/Old/Backfetch", directoryHint: .isDirectory)
        model.pickFolder()
        #expect(!model.canContinue)
        model.typedKey = RecoveryKey.random().text
        await model.next()
        #expect(model.problem != nil && opened == 0 && !model.typedKey.isEmpty)
        model.typedKey = " \(backend.key.text)\n"
        #expect(model.problem == nil)
        await model.next()
        #expect(opened == 1 && model.typedKey.isEmpty && model.step == .destination)
        let place = NewDestination.folder(URL(filePath: "/Volumes/Old/Backfetch/"))
        #expect(await backend.calls == [.openExisting(place), .openExisting(place)])
        await model.back()
        #expect(!model.opensExisting && model.place == nil && !model.canGoBack && chosen == 1)
    }

    // MARK: Leaving out, and the size of the disk

    private func path(_ name: String) -> String { "\(mac.home)/\(name)" }

    /// With 1 GB of files, and a disk for 500 MB.
    private func modelWithASmallDisk(current: BackupSettings? = nil) async -> SetupModel {
        await backend.set(filesSize: 1_000_000_000)
        await backend.set(room: 500_000_000)
        await backend.set(folderSizes: [
            .init(path: path("Documents"), bytes: 300_000_000),
            .init(path: path("Movies"), bytes: 600_000_000), .init(path: path("Empty"), bytes: 0),
        ])
        let model = SetupModel(backend: backend, mac: mac, current: current)
        model.pickFolder()
        await model.next()
        if model.step == .files {
            await model.next()
            await model.askForFolders()
        }
        #expect(model.step == .space && model.isDiskTooSmall && model.problem == nil)
        return model
    }

    private var measurements: Int {
        get async {
            await backend.calls.count { if case .filesSize = $0 { true } else { false } }
        }
    }

    @Test func foldersAreLeftOutBeforeTheFirstBackup() async {
        let model = await model(at: .files)
        mac.items = [URL(filePath: path("Movies"), directoryHint: .isDirectory)]
        await model.pickItemsToLeaveOut()
        await model.leaveOut([URL(filePath: path("Music")), URL(filePath: path("Downloads"))])
        await model.include([path("Music")])
        #expect(model.selection.leftOut == [path("Movies"), path("Downloads")])
        // All or nothing, and with the reason.
        await model.leaveOut(paths: [path("Pictures"), "/Applications"])
        #expect(model.problem?.words.contains("not in your home folder") == true)
        #expect(model.selection.leftOut == [path("Movies"), path("Downloads")])

        let chosen = model.selection
        await model.next()
        await model.askForFolders()
        #expect(model.step == .sheet)
        await model.next()
        typeKey(into: model)
        let typed = model.typed
        await model.next()
        #expect(await backend.calls.contains(.filesSize(chosen)))
        #expect(await backend.calls.last == .finishSetup(typed, chosen, sizeLimit: nil))
    }

    /// It is a warning. Compressed, the files may still fit.
    @Test func aDiskThatLooksTooSmallIsNamedAndSetupCanGoOn() async {
        let model = await modelWithASmallDisk()
        #expect(model.filesSize?.bytes == 1_000_000_000 && model.room == 500_000_000)
        #expect(model.largestFolders.map(\.path) == [path("Movies"), path("Documents")])
        #expect(model.canContinue && !model.isBusy)
        await model.next()
        #expect(model.step == .sheet)
    }

    @Test func oneClickLeavesAFolderOutAndTheResultFollows() async throws {
        let model = await modelWithASmallDisk()
        let movies = try #require(model.largestFolders.first)
        for _ in 0..<2 { await model.leaveOut(paths: [movies.path]) }
        #expect(model.filesSize?.bytes == 400_000_000)
        #expect(!model.isDiskTooSmall && model.isDiskLargeEnough)
        // The page stays, and each folder keeps its place: a second click must not leave out another one.
        #expect(model.step == .space && model.largestFolders.first == movies)
        #expect(model.isLeftOut(movies) && model.selection.leftOut == [movies.path])
        #expect(await measurements == 1)
        // This one was not measured, so everything is measured again.
        await model.leaveOut(paths: [path("Documents/Old")])
        #expect(await measurements == 2 && model.step == .space && model.filesSize != nil)
        await model.include([movies.path])
        #expect(await measurements == 3 && model.selection.leftOut == [path("Documents/Old")])
        await model.next()
        #expect(model.step == .sheet)
    }

    @Test func whatCouldNotBeMeasuredNeverCountsAsEnough() async {
        await backend.set(unmeasured: [path("Movies")])
        let model = await model(at: .folders)
        await model.askForFolders()
        #expect(model.step == .space && !model.isDiskLargeEnough && !model.isDiskTooSmall)
        #expect(model.filesSize?.unmeasured == [path("Movies")] && model.canContinue)
        // Nor a disk about which nothing is known.
        await backend.set(unmeasured: [])
        await backend.set(room: nil)
        await model.checkDisk(isNew: true)
        #expect(model.step == .space && !model.isDiskLargeEnough && !model.isDiskTooSmall)
        #expect(model.diskResult?.contains("how much space is free") == true)
    }

    /// The page shows this text, and VoiceOver reads it when it changes.
    @Test func saysWhatTheComparisonMeans() async {
        let model = await modelWithASmallDisk()
        #expect(model.diskResult?.contains("only has room for about") == true)
        await model.leaveOut(paths: [path("Movies")])
        #expect(model.diskResult?.hasSuffix("You can continue.") == true)
        await backend.set(unmeasured: [path("In iCloud")])
        await model.checkDisk(isNew: true)
        #expect(model.diskResult?.contains("at least") == true)
        #expect(model.diskResult?.contains("You can continue") == false)
        await backend.set(filesSize: nil)
        await model.checkDisk(isNew: true)
        #expect(model.diskResult?.contains("size was not measured") == true)
        await model.back()
        #expect(model.diskResult == nil)
    }

    @Test func measuringTheFilesForADiskCanBeCancelledOrFail() async {
        await backend.set(isMeasuringForEver: true)
        let model = await model(at: .folders)
        model.start { await $0.askForFolders() }
        while await measurements == 0 { await Task.yield() }
        #expect(model.step == .space && model.isMeasuring && model.canStop && !model.canContinue)
        model.stop()
        while model.isBusy { await Task.yield() }
        // Not measured again, or nobody could go on.
        #expect(model.step == .space && !model.isMeasuring && model.problem == nil)
        #expect(model.filesSize == nil && !model.isDiskLargeEnough && model.canContinue)
        await backend.set(isMeasuringForEver: false)
        await backend.set(filesSize: nil)
        await model.checkDisk(isNew: true)
        #expect(model.step == .space && model.problem == "It did not work." && model.canContinue)
        await model.next()
        #expect(model.step == .sheet && model.problem == nil)
        #expect(await measurements == 2)
    }

    @Test func aLargerDiskIsAskedForItsRoomWithoutMeasuringAgain() async {
        let model = await modelWithASmallDisk()
        for _ in 0..<3 { await model.back() }
        #expect(model.step == .destination)
        await backend.set(room: 2_000_000_000)
        for _ in 0..<3 { await model.next() }
        #expect(model.step == .sheet && model.room == 2_000_000_000)
        #expect(await measurements == 1)
    }

    /// Or the first backup would be incomplete.
    @Test func aFolderThatMacOSRefusesIsNotBackedUpAgainUnnoticed() async {
        let model = await model(at: .folders)
        let refused = FolderAccess(path: path("Music"), answer: .refused)
        await backend.set(access: [refused])
        await backend.set(room: 0)
        await model.askForFolders()
        await model.leaveOut(refused)
        await model.next()
        #expect(model.step == .space)
        await model.include([refused.path])
        #expect(model.step == .folders && model.blocked == [refused] && !model.canContinue)
    }

    @Test func whatIsLeftOutForAFurtherDestinationIsOnlySavedAtTheEnd() async throws {
        var settings = try BackupSettings.madeUp(DemoData.destinations(1))
        await backend.set(settings)
        let model = await modelWithASmallDisk(current: settings)
        await model.leaveOut(paths: [path("Movies")])
        #expect(await backend.configuration == settings)
        #expect(await backend.unfinishedChoice() == nil)
        let before = try #require(settings.selection)
        #expect(model.selection.leftOut == before.leftOut + [path("Movies")])
        // Only the settings change what counts for the others already.
        #expect(model.canInclude(path("Movies")))
        #expect(before.leftOut.allSatisfy { !model.canInclude($0) } && !before.leftOut.isEmpty)
        await model.include(Set(before.leftOut))
        #expect(model.selection.leftOut == before.leftOut + [path("Movies")])

        // Changed in the settings meanwhile.
        settings.selection?.include(before.leftOut[0])
        await backend.set(settings)
        for _ in 0..<2 { await model.next() }
        typeKey(into: model)
        let typed = model.typed
        await model.next()
        var expected = try #require(settings.selection)
        try expected.leaveOut(path("Movies"), home: mac.home)
        #expect(await backend.calls.last == .finishSetup(typed, expected, sizeLimit: nil))
    }

    /// For a further destination, no other page shows what was left out, and it counts for all of them. The next place may
    /// not need it.
    @Test(arguments: [SetupModel.Kind.disk, .s3])
    func whatWasLeftOutForASmallDiskIsForgottenWithThatDisk(next: SetupModel.Kind) async throws {
        let settings = try BackupSettings.madeUp(DemoData.destinations(1))
        await backend.set(settings)
        let model = await modelWithASmallDisk(current: settings)
        await model.leaveOut(paths: [path("Movies")])
        await model.back()
        #expect(model.step == .destination)
        await backend.set(room: 2_000_000_000)
        if next == .s3 { fillInStorage(model) }
        await model.next()
        #expect(model.selection == settings.selection)
        if next == .s3 {
            #expect(model.step == .space && model.sizeLimit.gigabytes == "2")
            await model.next()
        }
        #expect(model.step == .sheet)
        await model.next()
        typeKey(into: model)
        let typed = model.typed
        await model.next()
        #expect(
            await backend.calls.last
                == .finishSetup(
                    typed, try #require(settings.selection),
                    sizeLimit: next == .s3 ? 2_000_000_000 : nil))
    }

    /// It would make no sense there.
    @Test func aProblemWithTheListDoesNotFollowToTheNextPage() async {
        let model = await model(at: .files)
        await model.leaveOut(paths: ["/Applications"])
        #expect(model.problem != nil)
        await model.next()
        #expect(model.step == .folders && model.problem == nil)
    }

    /// Nobody has to leave out anything only because something could not be measured.
    @Test func foldersAreOnlyNamedIfTheDiskLooksTooSmall() async {
        await backend.set(unmeasured: [path("In iCloud")])
        await backend.set(folderSizes: [.init(path: path("Movies"), bytes: 600_000_000)])
        let model = await model(at: .folders)
        await model.askForFolders()
        #expect(model.step == .space && !model.isDiskTooSmall && model.largestFolders.isEmpty)
        await backend.set(room: 500_000_000)
        await model.checkDisk(isNew: true)
        #expect(model.isDiskTooSmall && model.largestFolders.map(\.path) == [path("Movies")])
    }

    @Test func aFolderIsTakenBackWithoutMeasuringAgain() async {
        let model = await modelWithASmallDisk()
        await model.leaveOut(paths: [path("Movies")])
        #expect(model.isDiskLargeEnough)
        await model.include([path("Movies")])
        #expect(model.isDiskTooSmall && model.selection.leftOut.isEmpty)
        #expect(await measurements == 1)
    }

    /// The disk can be gone by then.
    @Test func whatWasFreeBeforeDoesNotCountIfTheDiskCannotBeAsked() async {
        let model = await modelWithASmallDisk()
        await model.leaveOut(paths: [path("Movies")])
        #expect(model.isDiskLargeEnough)
        await backend.set(isFailing: true)
        await model.checkDisk()
        #expect(model.problem != nil && !model.isDiskLargeEnough && model.room == nil)
    }

    // MARK: Size limit

    private func fillInStorage(_ model: SetupModel) {
        model.kind = .s3
        model.s3 = S3Form(
            endpoint: "https://s3.example.com", bucket: "a", region: "eu", keyID: "id",
            secret: "secret")
    }

    private func modelAtSizeLimit() async -> SetupModel {
        let model = SetupModel(backend: backend, mac: mac)
        fillInStorage(model)
        for _ in 0..<2 { await model.next() }
        await model.askForFolders()
        #expect(model.step == .space)
        return model
    }

    @Test func storageGetsALimitOfTwiceTheFiles() async {
        let model = await modelAtSizeLimit()
        #expect(model.sizeLimit.gigabytes == "5" && model.problem == nil && model.canContinue)
        model.sizeLimit.gigabytes = "7"
        await model.next()
        #expect(model.step == .sheet)
        await model.back()
        // What was typed stays, and the files are not measured again.
        #expect(model.step == .space && model.sizeLimit.gigabytes == "7")
        #expect(await backend.calls.count { $0 == .filesSize(Selection()) } == 1)
        for _ in 0..<2 { await model.next() }
        typeKey(into: model)
        let typed = model.typed
        await model.next()
        #expect(model.step == .done)
        #expect(
            await backend.calls.last
                == .finishSetup(typed, Selection(), sizeLimit: 7_000_000_000))
    }

    /// macOS can ask for Touch ID before the sheet is shown, and that is nothing else.
    @Test func whileTheSheetIsFetchedNothingIsMeasuredOrAsked() async {
        for step in [SetupModel.Step.space, .folders] {
            let backend = TestBackend()
            let model = SetupModel(backend: backend, mac: mac)
            if step == .space { fillInStorage(model) } else { model.pickFolder() }
            for _ in 0..<2 { await model.next() }
            if step == .space { await model.askForFolders() }
            #expect(model.step == step)
            await backend.set(isWaitingForOwner: true)
            // From the folders, setup goes on by itself.
            model.start { if step == .space { await $0.next() } else { await $0.askForFolders() } }
            while await !backend.calls.contains(.newRecoverySheet) {
                await Task.yield()
            }
            #expect(model.isBusy && !model.isMeasuring && !model.isAskingForFolders)
            model.stop()
            while model.isBusy { await Task.yield() }
        }
    }

    @Test func otherFilesOrAnotherPlaceGetANewSuggestion() async {
        let model = await modelAtSizeLimit()
        model.sizeLimit.gigabytes = "7"
        for _ in 0..<2 { await model.back() }
        model.includesAppData = true
        await backend.set(filesSize: 10_000_000_000)
        await model.next()
        await model.askForFolders()
        #expect(model.step == .space && model.sizeLimit.gigabytes == "20")
        #expect(await backend.calls.last == .filesSize(Selection(parts: [.appData])))

        for _ in 0..<3 { await model.back() }
        #expect(model.step == .destination)
        model.kind = .disk
        model.pickFolder()
        for _ in 0..<3 { await model.next() }
        #expect(model.step == .sheet)
        await model.next()
        typeKey(into: model)
        let typed = model.typed
        await model.next()
        #expect(
            await backend.calls.last
                == .finishSetup(typed, Selection(parts: [.appData]), sizeLimit: nil))
    }

    /// Measures what is backed up now, which this setup does not ask about.
    @Test func aFurtherDestinationGetsALimitOfItsOwn() async throws {
        let old = try BackupSettings.madeUp([DemoData.server(sizeLimit: 1_000_000_000)])
        let model = SetupModel(backend: backend, mac: mac, current: old)
        // Changed in the settings window since then.
        var settings = old
        settings.selection?.parts = [.appData]
        await backend.set(settings)
        fillInStorage(model)
        await model.next()
        #expect(model.step == .space && model.sizeLimit.gigabytes == "5")
        #expect(await backend.calls.last == .filesSize(try #require(settings.selection)))
        await model.back()
        #expect(model.step == .destination)
    }

    @Test func withoutASuggestionALimitCanBeTyped() async {
        await backend.set(filesSize: nil)
        let model = await modelAtSizeLimit()
        #expect(model.problem == "It did not work." && !model.canContinue)
        await backend.set(isMeasuringForEver: true)
        model.start { await $0.suggestSizeLimit() }
        while await backend.calls.count(where: { $0 == .filesSize(Selection()) }) < 2 {
            await Task.yield()
        }
        #expect(model.canStop && model.isMeasuring)
        model.stop()
        while model.isBusy { await Task.yield() }
        #expect(!model.isMeasuring)
        #expect(model.step == .space && model.problem == nil && !model.canContinue)
        model.sizeLimit.gigabytes = "500"
        #expect(model.canContinue)
        await model.next()
        #expect(model.step == .sheet)
        // Without measuring again.
        await model.back()
        #expect(model.step == .space && !model.isBusy && model.sizeLimit.gigabytes == "500")
    }

    @Test(
        arguments: [
            ("", nil, false), (" 500 ", 500, false), ("0", nil, true), ("-1", nil, true),
            ("1.5", nil, true), ("1,000", nil, true), ("500 GB", nil, true),
            ("99999999999999999999", nil, true), ("9999999999", nil, true),
        ] as [(String, Int64?, Bool)])
    func onlyAWholeNumberIsALimit(text: String, gigabytes: Int64?, isWrong: Bool) {
        var form = SizeLimitForm()
        form.gigabytes = text
        #expect(form.bytes == gigabytes.map { $0 * 1_000_000_000 } && form.isWrong == isWrong)
    }

    @Test func aLimitBelowTheFilesIsTooLow() {
        var form = SizeLimitForm()
        form.measured(2_100_000_000)
        #expect(form.gigabytes == "5" && !form.isTooLow)
        form.gigabytes = "2"
        #expect(form.isTooLow && form.bytes != nil)
        // What was typed is not replaced.
        form.measured(1_900_000_000)
        #expect(form.gigabytes == "2" && !form.isTooLow)
        form = SizeLimitForm()
        form.measured(0)
        #expect(form.gigabytes == "1")
    }

    // MARK: Server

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
