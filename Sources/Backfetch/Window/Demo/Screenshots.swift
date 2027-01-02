#if DEBUG
    import AppKit
    import BackfetchCore
    import BackfetchEngine
    import SwiftUI

    /// Draws every window and menu with made-up data, in light and dark mode, without showing any of them.
    @MainActor
    enum Screenshots {
        static func all(into folder: URL) async throws {
            try await menus(into: folder)
            try await setup(into: folder)
            try await settings(into: folder)
            try await several(into: folder)
            try await browse(into: folder)
            try await restore(into: folder)
            try await versions(into: folder)
            try await fromFinder(into: folder)
            try await save(DogSheet(), "dog", into: folder)
            let sheet = RecoverySheet(folder: DemoData.folder, key: .random())
            try write(
                picture(of: SheetPage(sheet: sheet, paper: NSSize(width: 595, height: 842))),
                to: folder.appending(path: "recovery-sheet-printed.png"))
        }

        /// The app icon in all sizes, for `iconutil`.
        static func icon(into folder: URL) throws {
            for size in [16, 32, 128, 256, 512] {
                for scale in [1, 2] {
                    // Icons on the Mac have a margin of a tenth of their size.
                    let pixels = Double(size * scale)
                    let view = AppIcon(size: pixels * 0.805).frame(width: pixels, height: pixels)
                    let renderer = ImageRenderer(content: view)
                    guard let image = renderer.cgImage else { throw CannotDraw(name: "icon") }
                    let name = "icon_\(size)x\(size)\(scale == 2 ? "@2x" : "").png"
                    try write(NSBitmapImageRep(cgImage: image), to: folder.appending(path: name))
                }
            }
        }

        // MARK: Windows

        /// The model as the app has it after its start.
        private static func model(
            _ backend: DemoBackend, mac: DemoMac = DemoMac()
        ) async -> AppModel {
            let model = AppModel(backend: backend, mac: mac)
            await model.refresh()
            await model.repairJobs()
            await model.lookAtSheetQuestion()
            return model
        }

        private static func menus(into folder: URL) async throws {
            func model(_ scene: DemoScene, mac: DemoMac = DemoMac()) async throws -> AppModel {
                await Self.model(try DemoBackend(scene: scene, delay: .zero), mac: mac)
            }
            func save(
                _ model: AppModel, _ name: String, newVersion: NewVersion? = nil,
                maxHeight: Double = .infinity
            ) async throws {
                let view = MenuView(
                    app: model, open: { _ in }, showSheet: {}, quit: {}, newVersion: newVersion,
                    maxHeight: maxHeight)
                try await Self.save(view, "menu-\(name)", into: folder)
            }
            for scene in DemoScene.allCases { try await save(model(scene), scene.rawValue) }
            // As high as a small screen, where the upper part scrolls.
            try await save(model(.fiveProblems), "five-problems-small-screen", maxHeight: 700)

            for scene in [DemoScene.complete, .incomplete, .two] {
                try await save(
                    model(scene), "new-version-\(scene.rawValue)",
                    newVersion: NewVersion(madeUp: "1.2.3"))
            }

            for (name, scene) in [
                ("quit", DemoScene.complete), ("quit-new", .notSetUp), ("quit-empty", .empty),
                ("quit-backups-off", .backupsOff),
            ] {
                let quitting = try await model(scene)
                quitting.isAskingToQuit = true
                try await save(quitting, name)
            }
            let stopped = try await model(.threeWaiting)
            await stopped.destinations.last?.stop()
            try await save(stopped, "three-waiting-stopped")
            let silent = DemoMac()
            silent.allowsNotifications = false
            try await save(model(.complete, mac: silent), "notifications-off")

            for (name, restored) in [
                ("complete", RestoreResult.complete),
                ("missing", .incomplete(missed: [], reason: nil)),
            ] {
                let app = try await model(.complete)
                app.restore.open(DemoBackups(restored: restored, delay: .milliseconds(1)))
                try await restoreWithoutWindow(app.restore)
                try await save(app, "restored-\(name)")
                app.isAskingToQuit = true
                try await save(app, "quit-restored-\(name)")
            }

            for scene in [
                DemoScene.incomplete, .damaged, .failed, .fullDisk, .unreadable, .hotspotFailed,
            ] {
                let app = try await model(scene)
                guard let destination = app.only else { throw CannotDraw(name: scene.rawValue) }
                let view = DetailsView(
                    model: destination,
                    settings: SettingsModel(app))
                try await window(
                    view, .details(destination.id), "details-\(scene.rawValue)", into: folder)
            }
        }

        /// As if the user had closed the window meanwhile.
        private static func restoreWithoutWindow(_ choice: RestoreChoice) async throws {
            guard let model = choice.model else { return }
            await model.load()
            guard let snapshot = model.snapshot else { return }
            let work = Task {
                await model.restore([model.folder], from: snapshot, into: URL(filePath: "/a"))
            }
            while !model.isRunning { await Task.yield() }
            choice.close()
            await work.value
        }

        private static func setup(into folder: URL) async throws {
            func save(_ model: SetupModel, _ name: String) async throws {
                try await window(
                    SetupView(model: model, close: {}), .setup, "setup-\(name)", into: folder)
            }
            let backend = try DemoBackend(scene: .notSetUp, delay: .zero)
            let mac = DemoMac()

            let server = SetupModel(backend: backend, mac: mac)
            server.kind = .server
            try await save(server, "1-server")
            server.server = ServerForm(
                host: "backup.example.com", port: "22", user: "anna", path: "backups/mac")
            await server.connect()
            try await save(server, "1-server-connected")
            server.kind = .s3
            try await save(server, "1-s3")
            server.s3 = S3Form(
                endpoint: "http://s3.example.com", bucket: "anna-backup", region: "eu-central-1",
                keyID: "EXAMPLE", secret: "example")
            await server.next()
            try await save(server, "1-s3-problem")
            server.s3.endpoint = "https://s3.example.com"
            await server.next()
            await server.next()
            await server.askForFolders()
            for blocked in server.blocked { await server.leaveOut(blocked) }
            await server.next()
            try await save(server, "4-space")
            server.sizeLimit.gigabytes = "50"
            try await save(server, "4-space-too-low")

            let existing = SetupModel(backend: backend, mac: mac)
            existing.chooseExisting(true)
            try await save(existing, "existing")
            existing.pickFolder()
            existing.typedKey = "abcd-efgh"
            await existing.next()
            try await save(existing, "existing-problem")
            existing.kind = .server
            try await save(existing, "existing-server")
            existing.server = server.server
            await existing.connect()
            existing.isServerConfirmed = true
            existing.typedKey = "abcd-efgh"
            // The problem is below the end of the window, which has to scroll to it.
            try await window(
                SetupView(model: existing, close: {}), .setup, "setup-existing-server-problem",
                into: folder
            ) { await existing.next() }
            existing.kind = .s3
            try await save(existing, "existing-s3")

            let model = SetupModel(backend: backend, mac: mac)
            try await save(model, "1-disk")
            model.pickFolder()
            try await save(model, "1-disk-chosen")
            await model.next()
            try await save(model, "2-files")
            model.includesAppData = true
            try await save(model, "2-files-app-data")
            await model.next()
            try await save(model, "3-app-data")
            await model.back()
            model.includesAppData = false
            await model.next()
            try await save(model, "3-folders")
            await model.askForFolders()
            try await save(model, "3-folders-refused")
            for blocked in model.blocked { await model.leaveOut(blocked) }
            try await save(model, "3-folders-left-out")
            await model.next()
            try await save(model, "5-sheet")
            await model.next()
            try await save(model, "6-check-empty")
            let groups = await backend.newRecoverySheet().key.groups
            for number in model.groups { model.typed[number] = groups[number - 1] }
            model.typed[model.groups[0]] = String(
                repeating: "a", count: RecoveryKey.groupLength)
            await model.next()
            try await save(model, "6-check")
            model.typed[model.groups[0]] = groups[model.groups[0] - 1]
            await model.next()
            try await save(model, "7-done")

            let again = SetupModel(backend: backend, mac: mac, isAfterDamage: true)
            again.pickFolder()
            while again.step != .check {
                if again.step == .folders {
                    await again.askForFolders()
                    for blocked in again.blocked { await again.leaveOut(blocked) }
                }
                await again.next()
            }
            for number in again.groups { again.typed[number] = groups[number - 1] }
            await again.next()
            try await save(again, "7-done-after-damage")

            let refused = SetupModel(backend: backend, mac: mac)
            refused.pickFolder()
            await refused.next()
            refused.includesAppData = true
            await refused.next()
            await refused.askForFolders()
            try await save(refused, "3-app-data-refused")
            let allRefused = SetupModel(
                backend: try DemoBackend(
                    scene: .notSetUp, delay: .zero,
                    access: (1...240).map {
                        .init(
                            path: "\(mac.home)/Library/Containers/com.example.app\($0)",
                            answer: .refused)
                    }), mac: mac)
            allRefused.pickFolder()
            await allRefused.next()
            allRefused.includesAppData = true
            await allRefused.next()
            await allRefused.askForFolders()
            try await save(allRefused, "3-app-data-all-refused")

            let waiting = SetupModel(
                backend: try DemoBackend(
                    scene: .notSetUp, delay: .zero, answerDelay: .seconds(600)), mac: mac)
            waiting.pickFolder()
            await waiting.next()
            await waiting.next()
            waiting.start { await $0.askForFolders() }
            try await save(waiting, "3-folders-asking")
            waiting.cancel()

            let deep = "\(mac.home)/Documents/\(String(repeating: "A long folder name/", count: 6))"
            let many = SetupModel(
                backend: try DemoBackend(
                    scene: .backupsOff, destinations: [], delay: .zero,
                    access: (1...4).map { .init(path: "\(deep)\($0)", answer: .refused) }),
                mac: mac)
            many.pickFolder()
            await many.next()
            await many.next()
            await many.askForFolders()
            try await save(many, "3-folders-long")
            for blocked in many.blocked { await many.leaveOut(blocked) }
            await many.next()
            let shown = many.sheet?.key.groups ?? []
            await many.next()
            for number in many.groups { many.typed[number] = shown[number - 1] }
            await many.next()
            try await save(many, "7-done-problem")

            let longPath = DemoMac()
            longPath.folder = URL(
                filePath:
                    "/Volumes/Backup Disk/\(String(repeating: "A long folder name/", count: 6))")
            let long = SetupModel(backend: backend, mac: longPath)
            long.pickFolder()
            try await save(long, "1-disk-long")

            let asking = SetupModel(
                backend: try DemoBackend(scene: .notSetUp, delay: .seconds(600)), mac: mac)
            asking.pickFolder()
            asking.start { await $0.next() }
            try await save(asking, "1-waiting")
            asking.cancel()

            let measuring = SetupModel(
                backend: try DemoBackend(scene: .notSetUp, delay: .zero), mac: mac,
                current: try await DemoBackend(scene: .complete).settings())
            measuring.kind = .s3
            measuring.s3 = server.s3
            await measuring.next()
            measuring.sizeLimit = SizeLimitForm()
            try await save(measuring, "4-space-cancelled")

            try await disk(into: folder)
        }

        /// Leaving out folders before the first backup, and a disk that looks too small.
        private static func disk(into folder: URL) async throws {
            func save(_ model: SetupModel, _ name: String) async throws {
                // Also what is below the end of the window.
                try await window(
                    SetupView(model: model, close: {}, height: 900), .setup, name, into: folder)
            }
            /// Until the page about the disk, with "Downloads" left out.
            func model(
                room: Int64, canMeasureAll: Bool = true, hasLongNames: Bool = false,
                measuringDelay: Duration? = nil
            ) async throws -> SetupModel {
                let mac = DemoMac()
                let model = SetupModel(
                    backend: try DemoBackend(
                        scene: .notSetUp, delay: .zero, access: [], room: room,
                        canMeasureAll: canMeasureAll, hasLongNames: hasLongNames,
                        measuringDelay: measuringDelay), mac: mac)
                model.pickFolder()
                await model.next()
                await model.leaveOut(paths: ["\(mac.home)/Downloads"])
                await model.next()
                return model
            }
            let small = try await model(room: 49_000_000_000)
            await small.back()
            try await save(small, "setup-2-files-left-out")
            await small.next()
            await small.askForFolders()
            try await window(
                SetupView(model: small, close: {}), .setup, "setup-4-disk-too-small", into: folder)
            try await save(small, "setup-4-disk-too-small-all")
            await small.leaveOut(paths: small.largestFolders.prefix(1).map(\.path))
            try await save(small, "setup-4-disk-one-left-out")
            await small.leaveOut(paths: small.largestFolders.prefix(2).map(\.path))
            try await save(small, "setup-4-disk-fits-now")

            for (name, room) in [("too-small", 49), ("maybe", 500)] as [(String, Int64)] {
                let unclear = try await model(room: room * 1_000_000_000, canMeasureAll: false)
                await unclear.askForFolders()
                try await save(unclear, "setup-4-disk-not-all-measured-\(name)")
            }

            let long = try await model(room: 49_000_000_000, hasLongNames: true)
            await long.askForFolders()
            try await save(long, "setup-4-disk-long-names")
            await long.leaveOut(paths: long.largestFolders.prefix(3).map(\.path))
            try await save(long, "setup-4-disk-long-names-left-out")

            let slow = try await model(room: 49_000_000_000, measuringDelay: .seconds(600))
            slow.start { await $0.askForFolders() }
            while !slow.isMeasuring { await Task.yield() }
            try await save(slow, "setup-4-disk-measuring")
            slow.stop()
            while slow.isBusy { await Task.yield() }
            try await save(slow, "setup-4-disk-cancelled")

            let backend = try DemoBackend(scene: .two, delay: .zero, room: 49_000_000_000)
            let further = SetupModel(
                backend: backend, mac: DemoMac(), current: try await backend.settings())
            further.pickFolder()
            await further.next()
            try await window(
                SetupView(model: further, close: {}), .setup, "add-2-disk-too-small", into: folder)
            try await save(further, "add-2-disk-too-small-all")
            await further.leaveOut(paths: further.largestFolders.prefix(1).map(\.path))
            try await save(further, "add-2-disk-one-left-out")
        }

        /// The setup of a further destination, and restoring if there are several.
        private static func several(into folder: URL) async throws {
            let mac = DemoMac()
            let backend = try DemoBackend(scene: .two, delay: .zero)
            func save(_ model: SetupModel, _ name: String) async throws {
                try await window(
                    SetupView(model: model, close: {}), .setup, "add-\(name)", into: folder)
            }
            let setup = SetupModel(
                backend: backend, mac: mac, current: try await backend.settings())
            setup.pickFolder()
            try await save(setup, "1-disk")
            setup.kind = .s3
            try await save(setup, "1-s3")
            setup.kind = .disk
            await setup.next()
            try await save(setup, "3-sheet")
            await setup.next()
            let groups = await backend.newRecoverySheet().key.groups
            for number in setup.groups { setup.typed[number] = groups[number - 1] }
            await setup.next()
            try await save(setup, "4-done")
            setup.kind = .s3
            try await save(setup, "4-done-s3")

            for scene in [DemoScene.two, .fiveProblem] {
                let app = await model(try DemoBackend(scene: scene, delay: .zero))
                app.restore.open(app.destinations)
                try await window(
                    RestoreWindow(app: app), .restore, "restore-choose-\(scene.rawValue)",
                    into: folder)
                guard scene == .two, let last = app.destinations.last else { continue }
                app.restore.choose(last)
                try await window(
                    RestoreWindow(app: app), .restore, "restore-chosen", into: folder)
                for (name, path, isFolder) in [
                    ("folder", "Documents", true), ("file", "Documents/Contract.pdf", false),
                ] {
                    app.restore.close()
                    app.restore.open(
                        FinderItem(path: "\(mac.home)/\(path)", isFolder: isFolder),
                        selection: app.settings?.selection, app.destinations)
                    if isFolder {
                        try await window(
                            RestoreWindow(app: app), .restore, "finder-choose", into: folder)
                    }
                    app.restore.choose(last)
                    try await window(
                        RestoreWindow(app: app), .restore, "finder-chosen-\(name)", into: folder)
                }
            }

            // On a new Mac, after restoring from backups that were opened with a recovery sheet.
            let new = await model(try DemoBackend(scene: .notSetUp))
            let done = RestoreModel(
                backups: DemoBackups(), mac: mac,
                work: .done(.complete, URL(filePath: "\(mac.home)/Desktop/Restored")))
            try await window(
                RestoreView(model: done, reminder: new.setupReminder), .restore,
                "restore-done-new-mac", into: folder)

            let one = await model(try DemoBackend(scene: .complete, delay: .zero))
            one.restore.open(one.destinations)
            try await window(RestoreWindow(app: one), .restore, "restore-one", into: folder)
            one.restore.chooseAgain()
            try await window(RestoreWindow(app: one), .restore, "restore-one-choose", into: folder)
        }

        /// "Browse Backups in Finder", and quitting while the backups are there.
        private static func browse(into folder: URL) async throws {
            let mac = DemoMac()
            let damaged = await model(try DemoBackend(scene: .damaged, delay: .zero))
            try await window(
                BrowseWindow(
                    app: damaged,
                    model: BrowseModel(
                        mac: mac, work: .someAreDamaged, destination: damaged.destinations.first)),
                .browse, "browse-one-damaged", into: folder)
            for (count, scene) in [("one", DemoScene.complete), ("several", .five)] {
                let app = await model(try DemoBackend(scene: scene, delay: .zero))
                func save(_ work: BrowseModel.Work, _ name: String, details: Bool = false)
                    async throws
                {
                    let browse = BrowseModel(
                        mac: mac, work: work,
                        destination: work == .choosing ? nil : app.destinations.first)
                    try await window(
                        BrowseWindow(app: app, model: browse)
                            .environment(\.showsProblemDetails, details), .browse,
                        "browse-\(count)-\(name)", into: folder)
                }
                let why = Explanation(
                    restic: "ssh: connect to host backup.example.com port 22: Operation timed out",
                    exitCode: 1)
                let noAnswer = BrowseProblem(why.words, details: why.details)
                if count == "several" { try await save(.choosing, "choose") }
                try await save(.connecting, "opening")
                try await save(.failed(noAnswer), "failed")
                try await save(.failed(noAnswer), "failed-details", details: true)
                try await save(
                    .failed(.init(MissingSecret.recoveryKey, needsKeys: true)), "no-key")
                try await save(.someAreDamaged, "unreadable")
                try await save(
                    .failed(.init(KnownCause.damagedData.words, needsRepair: true)), "damaged-data")
                try await save(
                    .failed(
                        .init(
                            "\(UnreadableBackups(others: [])) The repair guide says what you can still try.",
                            needsRepair: true)), "all-damaged")
                try await save(.noBackups, "no-backups")
            }

            for isInUse in [false, true] {
                let backend = try DemoBackend(scene: .complete, delay: .zero)
                let app = await model(backend)
                app.browse.open(app.destinations)
                while app.browse.work == .connecting { await Task.yield() }
                app.isAskingToQuit = true
                await backend.set(areVolumesInUse: isInUse)
                if isInUse { _ = await app.prepareToQuit() }
                try await save(
                    MenuView(app: app, open: { _ in }, showSheet: {}, quit: {}),
                    isInUse ? "menu-quit-in-use" : "menu-quit-browsing", into: folder)
                guard let first = app.destinations.first else { continue }
                if isInUse {
                    await app.remove(first)
                    let choice = DestinationChoice()
                    choice.update(app)
                    try await window(
                        SettingsView(model: SettingsModel(app), choice: choice, add: {}),
                        .settings, "settings-remove-in-use", into: folder)
                } else {
                    try await save(
                        RemoveDestinationView(app: app, destination: first, close: {}),
                        "settings-remove-browsing", into: folder)
                    await backend.set(ejectDelay: .seconds(600))
                    let quitting = Task { await app.prepareToQuit() }
                    while !app.isEjecting { await Task.yield() }
                    try await save(
                        MenuView(app: app, open: { _ in }, showSheet: {}, quit: {}),
                        "menu-quit-ejecting", into: folder)
                    quitting.cancel()
                    _ = await quitting.value
                }
            }
        }

        private static func settings(into folder: URL) async throws {
            func view(
                _ app: AppModel, choose index: Int? = nil, height: Double = 823,
                change: (SettingsModel) async -> Void = { _ in }
            ) async -> SettingsView {
                let model = SettingsModel(app)
                await change(model)
                let choice = DestinationChoice()
                if let index { choice.id = app.destinations[index].id }
                choice.update(app)
                return SettingsView(model: model, choice: choice, add: {}, height: height)
            }
            func save(_ view: SettingsView, _ name: String) async throws {
                try await window(view, .settings, "settings\(name)", into: folder)
            }
            func dialog(_ view: some View, _ name: String) async throws {
                try await Self.save(view, "settings-\(name)", into: folder)
            }
            func model(_ scene: DemoScene, delay: Duration = .zero) async throws -> AppModel {
                await Self.model(try DemoBackend(scene: scene, delay: delay))
            }

            let app = try await model(.complete)
            let off = try await model(.turnedOff)
            try await dialog(TurnOffView(app: app, close: {}), "turn-off")
            for (name, app) in [("on", app), ("off", off)] {
                try await dialog(
                    TurnOffSection(app: app).padding(28).frame(width: 580), "end-\(name)")
            }
            try await dialog(CreditsView(close: {}), "credits")
            let credits = try Credits.load()
            for file in credits.others.map(\.file) + [Credits.ownLicence] {
                try await dialog(
                    CreditsView(shown: file, close: {}),
                    "credits-\(file.replacing(".txt", with: "").lowercased())")
            }
            try await dialog(
                CreditsView(credits: .failure(Credits.Missing()), close: {}),
                "credits-problem")
            try await save(view(app), "")
            for (scene, chosen) in [
                (DemoScene.two, Int?.none), (.two, 1), (.five, 2), (.fiveRunning, nil),
                (.fiveProblem, 2), (.fiveProblems, 3), (.fiveTurnedOff, 0), (.empty, nil),
                (.damagedSettings, nil),
            ] {
                let name = "-\(scene.rawValue)" + (chosen.map { "-chosen-\($0 + 1)" } ?? "")
                try await save(
                    view(try await model(scene), choose: chosen, height: 1300), name)
            }
            for scene in [DemoScene.complete, .two, .five] {
                let app = try await model(scene)
                guard let first = app.destinations.first else { continue }
                try await dialog(
                    RemoveDestinationView(app: app, destination: first, close: {}),
                    "remove-\(scene.rawValue)")
            }

            let shared = SettingsModel(app)
            try await dialog(NotBackedUpView(model: shared, close: {}), "not-backed-up")
            shared.isEnteringKey = true
            shared.typedKey = "abcd-efgh"
            await shared.saveKey()
            try await dialog(KeyView(model: shared), "key")
            try await dialog(
                KeyView(model: SettingsModel(try await model(.five))), "key-several")
            try await save(view(app) { await $0.setAppData(true) }, "-app-data")
            try await save(
                view(try await model(.complete)) {
                    await $0.include(Set($0.leftOut))
                    await $0.leaveOut(paths: ["/Volumes/Other"])
                }, "-problem")

            // Each destination for itself.
            let unlimited = await Self.model(
                try DemoBackend(
                    scene: .complete, destinations: [try DemoData.server(sizeLimit: nil)],
                    delay: .zero))
            try await save(view(unlimited, height: 1040), "-no-limit")
            let five = try await model(.five)
            let server = DestinationSettings(five.destinations[1], in: five)
            await server.showSheet()
            if let sheet = server.sheet {
                try await dialog(RecoverySheetView(model: server, sheet: sheet), "sheet")
            }
            server.editSizeLimit()
            while server.isMeasuring { await Task.yield() }
            try await dialog(SizeLimitView(model: server), "new-limit")
            server.closeSizeLimit()
            let slow = try await model(.five, delay: .seconds(600))
            let measuring = DestinationSettings(slow.destinations[1], in: slow)
            measuring.editSizeLimit()
            try await dialog(SizeLimitView(model: measuring), "new-limit-measuring")
            measuring.closeSizeLimit()
            let cloud = DestinationSettings(five.destinations[2], in: five)
            cloud.editLogin()
            if let login = cloud.login {
                try await dialog(LoginView(model: login, showSheet: {}), "login-s3")
            }
            func edit(_ app: AppModel) async -> LoginModel? {
                let server = DestinationSettings(app.destinations[1], in: app)
                server.editLogin()
                await server.login?.loadOurKey()
                return server.login
            }
            if let login = await edit(slow) {
                login.start()
                while !login.isBusy { await Task.yield() }
                try await dialog(LoginView(model: login, showSheet: {}), "login-server-busy")
                login.close()
            }
            if let login = await edit(five) {
                func picture(_ name: String) async throws {
                    try await dialog(LoginView(model: login, showSheet: {}), "login-server\(name)")
                }
                try await picture("")
                login.server.port = "no"
                await login.save()
                try await picture("-problem")
                login.server.port = "22"
                login.server.host = DemoData.otherServer
                await login.save()
                try await picture("-new-key")
                login.isServerConfirmed = true
                await login.save()
                try await picture("-saved")
            }

            let many = SettingsModel(slow)
            await many.leaveOut(
                paths: (1...9).map {
                    "\(DemoData.home)/Documents/A folder with a name that is far too long for one line of this window \($0)"
                })
            let asking = Task { await many.setAppData(true) }
            while !many.isAskingForFolders { await Task.yield() }
            try await save(
                SettingsView(model: many, choice: DestinationChoice(), add: {}),
                "-asking")
            many.stopAsking()
            await asking.value
        }

        private static func versions(into folder: URL) async throws {
            let mac = DemoMac()
            func save(
                _ file: String, _ name: String, part: DemoPart = .complete,
                delay: Duration = .zero, change: (inout FileVersions) -> Void = { _ in }
            ) async throws {
                let backend = DemoBackups(part: part, delay: delay)
                let restore = RestoreModel(backups: backend, mac: mac)
                await restore.load()
                let path = "\(mac.home)/\(file)"
                var found = DemoData.versions(of: path, in: restore.snapshots ?? [])
                change(&found)
                let model = VersionsModel(
                    path: path, backups: backend, snapshots: restore.snapshots ?? [],
                    explain: { mac.explain($0) },
                    search: delay == .zero ? .done(found) : .running(nil))
                model.selected = found.versions.first?.snapshot.id
                restore.versions = model
                try await window(
                    RestoreView(model: restore), .restore, "versions-\(name)", into: folder)
            }
            try await save("Documents/Contract.pdf", "list")
            try await save("Documents/Contract.pdf", "searching", delay: .milliseconds(400))
            try await save("Virtual Machines/Linux.img", "may-be-unusable")
            try await save("Documents/Contract.pdf", "damaged", part: .damaged) {
                $0.unsearched = 2
            }
            try await save("Documents/Contract.pdf", "none") { $0.versions = [] }
        }

        /// The restore window for an item that was chosen in Finder.
        private static func fromFinder(into folder: URL) async throws {
            let mac = DemoMac()
            let selection = try DemoData.selection()
            for (name, path, isFolder) in [
                ("folder", "\(mac.home)/Documents", true),
                ("missing-folder", DemoData.deletedFolder, true),
                ("outside", "/Volumes/Films/Holiday.mov", false),
                ("left-out", "\(mac.home)/Downloads/Tickets.pdf", false),
            ] {
                let backend = DemoBackups(delay: .zero)
                let restore = RestoreModel(
                    backups: backend, mac: mac, item: .init(path: path, isFolder: isFolder),
                    selection: selection)
                await restore.load()
                if name == "left-out" {
                    restore.versions = VersionsModel(
                        path: path, backups: backend, snapshots: [], explain: { mac.explain($0) },
                        search: .done(.init(versions: [], unsearched: 0)))
                }
                try await window(
                    RestoreView(model: restore, source: .init(name: "Backup Disk")), .restore,
                    "finder-\(name)", into: folder)
            }
        }

        private static func restore(into folder: URL) async throws {
            func save(_ model: RestoreModel, _ name: String) async throws {
                try await window(
                    RestoreView(model: model), .restore, "restore-\(name)", into: folder)
            }
            let mac = DemoMac()
            let model = RestoreModel(backups: DemoBackups(), mac: mac)
            await model.load()
            try await save(model, "home")
            if let incomplete = model.snapshots?[1] { await model.open(incomplete) }
            await model.open(folder: "\(mac.home)/Documents")
            model.selected = ["\(mac.home)/Documents/Contract.pdf", "\(mac.home)/Documents/Taxes"]
            try await save(model, "incomplete-backup")
            let deep =
                "\(mac.home)/Library/Mobile Documents/com~apple~CloudDocs/Family/A folder with a long name for the photos of our summer holiday"
            await model.open(folder: deep)
            model.selected = ["\(deep)/Photo.heic"]
            try await save(model, "one-file")

            let incomplete = RestoreModel(
                backups: DemoBackups(delay: .zero), mac: mac)
            await incomplete.load()
            if let snapshot = incomplete.snapshots?[1] {
                await incomplete.open(snapshot)
                await incomplete.restore([mac.home], from: snapshot, into: URL(filePath: mac.home))
            }
            try await save(incomplete, "done-incomplete-backup")

            let damaged = RestoreModel(backups: DemoBackups(part: .damaged), mac: mac)
            await damaged.load()
            try await save(damaged, "damaged-backup")
            try await window(
                RestoreView(model: model, source: .init(name: "Backup Disk", isDamaged: true)),
                .restore, "restore-after-damage", into: folder)

            let missing = RestoreModel(backups: DemoBackups(part: .diskMissing), mac: mac)
            await missing.load()
            try await save(missing, "disk-missing")

            let place = URL(
                filePath: "/Users/anna/Desktop/Restored by Backfetch 2026-12-28 at 14.30.05")
            let unfinished = RestoreResult.unfinished(place)
            func noSpace(_ partial: URL?) -> RestoreModel.Work {
                let error = RestoreError.notEnoughSpace(
                    missing: 12_300_000_000, isOnThisMac: true, folder: partial)
                return .failed(Explanation(mac.short(error.description)), partial)
            }
            for (name, work) in [
                ("getting-ready", RestoreModel.Work.running(nil)),
                ("running", .running(DemoData.restoreProgress(0.6))),
                ("done", .done(.complete, place)), ("stopped", .stopped(unfinished)),
                ("stopped-early", .stopped(nil)),
                (
                    "failed", .failed(Explanation(RepositoryError.noAnswer(reason: nil)), nil)
                ), ("no-space", noSpace(nil)), ("no-space-any-more", noSpace(unfinished)),
                (
                    "missing-files",
                    .done(
                        .incomplete(
                            missed: [
                                .init(
                                    path: "\(mac.home)/Documents/Contract.pdf",
                                    reason: "It was not restored.")
                            ], reason: nil), RestoreResult.withGaps(place))
                ),
            ] {
                try await save(
                    RestoreModel(backups: DemoBackups(), mac: mac, work: work), name
                )
            }
        }

        // MARK: Drawing

        struct CannotDraw: Error, CustomStringConvertible {
            var name: String
            var description: String { "The picture “\(name)” could not be drawn." }
        }

        /// - Parameter change: what happens while the window is there.
        private static func window(
            _ view: some View, _ kind: AppWindow, _ name: String, into folder: URL,
            change: () async -> Void = {}
        ) async throws {
            try await save(view, name, title: kind.title, into: folder, change: change)
        }

        /// Without a title, the view is drawn without a window around it.
        private static func save(
            _ view: some View, _ name: String, title: String? = nil, into folder: URL,
            change: () async -> Void = {}
        ) async throws {
            let window =
                if let title {
                    PictureWindow(title: title, content: view)
                } else {
                    PictureWindow(
                        contentViewController: NSHostingController(rootView: view.onPaper()))
                }
            if title == nil { window.styleMask = .borderless }
            defer { window.contentViewController = nil }
            try await settle(window)
            await change()
            for (mode, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                // Some controls take their colour from the app and not from the window.
                NSApp.appearance = NSAppearance(named: appearance)
                try await settle(window)
                guard let content = window.contentView else { throw CannotDraw(name: name) }
                let whole = title == nil ? content : content.superview ?? content
                try write(picture(of: whole), to: folder.appending(path: "\(name)-\(mode).png"))
            }
        }

        /// Lists and tasks of the views need a moment.
        private static func settle(_ window: NSWindow) async throws {
            window.layoutIfNeeded()
            try await Task.sleep(for: .milliseconds(300))
            window.layoutIfNeeded()
        }

        private static func picture(of view: NSView) throws -> NSBitmapImageRep {
            let size = view.bounds.size
            guard
                let picture = NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: Int(size.width * 2),
                    pixelsHigh: Int(size.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
                    hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                    bitsPerPixel: 0)
            else { throw CannotDraw(name: view.className) }
            picture.size = size
            view.cacheDisplay(in: view.bounds, to: picture)
            return picture
        }

        private static func write(_ picture: NSBitmapImageRep, to file: URL) throws {
            guard let data = picture.representation(using: .png, properties: [:]) else {
                throw CannotDraw(name: file.lastPathComponent)
            }
            try data.write(to: file)
        }
    }

    /// Never on the screen, but drawn like the window in front.
    private final class PictureWindow: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        // AppKit asks these, which are not public, when it chooses the colours of buttons. Without them,
        // the pictures only show the grey of a window in the background.
        @objc func hasKeyAppearance() -> Bool { true }
        @objc func hasMainAppearance() -> Bool { true }
        @objc(_hasActiveAppearance) func hasActiveAppearance() -> Bool { true }
        @objc(_hasActiveControls) func hasActiveControls() -> Bool { true }
    }

    /// All pictures of the dog, large and in their real size.
    private struct DogSheet: View {
        private let rows: [(String, [DogFrame])] = [
            ("Asleep", [.init(DogShow.still(for: .asleep), 0)]), ("Wakes up", DogPose.wakesUp),
            ("Picks up a file", DogPose.picksUpFile), ("Runs", DogPose.runs),
            ("Puts down the file", DogPose.putsDownFile), ("Sniffs", DogPose.sniffs),
            ("Lies down", DogPose.liesDown), ("Sits down", DogPose.sitsDown),
            ("Asks", DogPose.asks),
            ("Stands up", DogPose.standsUp),
        ]

        var body: some View {
            Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 14) {
                ForEach(rows, id: \.0) { name, frames in
                    GridRow {
                        Text(name).fixedSize()
                        HStack(spacing: 8) {
                            ForEach(Array(frames.prefix(22).enumerated()), id: \.offset) {
                                _, frame in
                                DogPicture(pose: frame.pose, width: 56)
                            }
                        }
                        if let first = frames.first { Image(nsImage: first.pose.image) }
                    }
                }
            }
            .padding(20)
        }
    }
#endif
