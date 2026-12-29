#if DEBUG
    import AppKit
    import BackfetchCore
    import SwiftUI

    /// Draws every window and menu with made-up data, in light and dark mode, without showing any of them.
    @MainActor
    enum Screenshots {
        static func all(into folder: URL) async throws {
            try await menus(into: folder)
            try await setup(into: folder)
            try await settings(into: folder)
            try await secondPlace(into: folder)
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

        private static func menus(into folder: URL) async throws {
            func model(
                _ scene: DemoScene, mac: DemoMac = DemoMac(), restore: RestoreModel? = nil
            ) async -> AppModel {
                let model = AppModel(
                    backend: DemoBackend(scene: scene), mac: mac, restore: restore)
                await model.refresh()
                await model.repairJob()
                await model.lookAtSheetQuestion()
                return model
            }
            func save(
                _ model: AppModel, _ name: String, scene: DemoScene = .complete,
                newVersion: NewVersion? = nil
            ) async throws {
                let second = AppModel(
                    place: .second,
                    backend: DemoBackend(
                        scene: scene.inSecondPlace,
                        configuration: try DemoData.onServer(sizeLimit: nil)), mac: DemoMac())
                await second.refresh()
                let places = Places(first: model, second: second)
                let view = MenuView(
                    places: places, open: { _, _ in }, showSheet: {}, quit: {},
                    newVersion: newVersion)
                try await Self.save(view, "menu-\(name)", into: folder)
            }
            for scene in DemoScene.allCases {
                try await save(model(scene), scene.rawValue, scene: scene)
            }

            for scene in [DemoScene.complete, .incomplete, .twoPlaces] {
                try await save(
                    model(scene), "new-version-\(scene.rawValue)", scene: scene,
                    newVersion: NewVersion(madeUp: "1.2.3"))
            }

            let quitting = await model(.complete)
            quitting.isAskingToQuit = true
            try await save(quitting, "quit")
            let restoring = await model(
                .complete,
                restore: RestoreModel(
                    backups: DemoBackend(scene: .complete), mac: DemoMac(), work: .running(nil)))
            restoring.isAskingToQuit = true
            try await save(restoring, "quit-restoring")
            let unused = await model(.notSetUp)
            unused.isAskingToQuit = true
            try await save(unused, "quit-new")
            let silent = DemoMac()
            silent.allowsNotifications = false
            try await save(model(.complete, mac: silent), "notifications-off")

            for scene in [DemoScene.incomplete, .damaged] {
                let backend = DemoBackend(scene: scene)
                let view = DetailsView(
                    model: await model(scene),
                    settings: SettingsModel(backend: backend, mac: DemoMac()))
                try await window(view, .details, "missed-files-\(scene.rawValue)", into: folder)
            }
        }

        private static func setup(into folder: URL) async throws {
            func save(_ model: SetupModel, _ name: String) async throws {
                try await window(
                    SetupView(model: model, close: {}), .setup, "setup-\(name)", into: folder)
            }
            let backend = DemoBackend(scene: .notSetUp, delay: .zero)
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
            for blocked in server.blocked { server.leaveOut(blocked) }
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
            model.scope = .everything
            await model.next()
            try await save(model, "3-everything")
            await model.back()
            model.scope = .myFiles
            await model.next()
            try await save(model, "3-folders")
            await model.askForFolders()
            try await save(model, "3-folders-refused")
            for blocked in model.blocked { model.leaveOut(blocked) }
            try await save(model, "3-folders-left-out")
            await model.next()
            try await save(model, "4-sheet")
            await model.next()
            try await save(model, "5-check-empty")
            let groups = await backend.recoverySheet(forSetup: true).key.groups
            for number in model.groups { model.typed[number] = groups[number - 1] }
            model.typed[model.groups[0]] = String(
                repeating: "a", count: RecoveryKey.groupLength)
            await model.next()
            try await save(model, "5-check")
            model.typed[model.groups[0]] = groups[model.groups[0] - 1]
            await model.next()
            try await save(model, "6-done")

            let refused = SetupModel(backend: backend, mac: mac)
            refused.pickFolder()
            await refused.next()
            refused.scope = .everything
            await refused.next()
            await refused.askForFolders()
            try await save(refused, "3-everything-refused")

            let waiting = SetupModel(
                backend: DemoBackend(
                    scene: .notSetUp, delay: .zero, answerDelay: .seconds(600)), mac: mac)
            waiting.pickFolder()
            await waiting.next()
            await waiting.next()
            waiting.start { await $0.askForFolders() }
            try await save(waiting, "3-folders-asking")
            waiting.cancel()

            let deep = "\(mac.home)/Documents/\(String(repeating: "A long folder name/", count: 6))"
            let many = SetupModel(
                backend: DemoBackend(
                    scene: .backupsOff, delay: .zero,
                    access: (1...4).map { .init(path: "\(deep)\($0)", answer: .refused) }),
                mac: mac)
            many.pickFolder()
            await many.next()
            await many.next()
            await many.askForFolders()
            try await save(many, "3-folders-long")
            for blocked in many.blocked { many.leaveOut(blocked) }
            await many.next()
            let shown = many.sheet?.key.groups ?? []
            await many.next()
            for number in many.groups { many.typed[number] = shown[number - 1] }
            await many.next()
            try await save(many, "6-done-problem")

            let longPath = DemoMac()
            longPath.folder = URL(
                filePath:
                    "/Volumes/Backup Disk/\(String(repeating: "A long folder name/", count: 6))")
            let long = SetupModel(backend: backend, mac: longPath)
            long.pickFolder()
            try await save(long, "1-disk-long")

            let change = SetupModel(backend: backend, mac: mac, isChange: true)
            change.pickFolder()
            try await save(change, "change")

            let asking = SetupModel(
                backend: DemoBackend(scene: .notSetUp, delay: .seconds(600)), mac: mac)
            asking.pickFolder()
            asking.start { await $0.next() }
            try await save(asking, "1-waiting")
            asking.cancel()

            let measuring = SetupModel(
                backend: DemoBackend(scene: .notSetUp, delay: .zero), mac: mac,
                isChange: true)
            measuring.kind = .s3
            measuring.s3 = server.s3
            await measuring.next()
            measuring.sizeLimit = SizeLimitForm()
            try await save(measuring, "4-space-cancelled")
        }

        /// The setup and the settings of a second place.
        private static func secondPlace(into folder: URL) async throws {
            let mac = DemoMac()
            let first = DemoBackend(scene: .complete, delay: .zero)
            func save(_ model: SetupModel, _ name: String) async throws {
                try await window(
                    SetupView(model: model, title: "Second Backup Place", close: {}), .setup,
                    "second-\(name)", into: folder)
            }
            let new = DemoBackend(scene: .notSetUp, delay: .zero, first: first)
            let setup = SetupModel(place: .second, backend: new, first: first, mac: mac)
            setup.pickFolder()
            try await save(setup, "setup-1-disk")
            setup.kind = .s3
            try await save(setup, "setup-1-s3")
            setup.kind = .disk
            await setup.next()
            try await save(setup, "setup-2-sheet")
            await setup.next()
            let groups = await new.recoverySheet(forSetup: true).key.groups
            for number in setup.groups { setup.typed[number] = groups[number - 1] }
            await setup.next()
            try await save(setup, "setup-3-done")

            for (scene, limit) in [
                (DemoScene.complete, Int64(200_000_000_000)), (.damagedSettings, 0),
            ] {
                let backend = DemoBackend(
                    scene: scene, configuration: try DemoData.onServer(sizeLimit: limit),
                    delay: .zero, first: first)
                let places = Places(
                    first: AppModel(backend: first, mac: mac),
                    second: AppModel(place: .second, backend: backend, mac: mac))
                await places.refresh()
                func saveMenu(_ places: Places, _ name: String) async throws {
                    let menu = MenuView(
                        places: places, open: { _, _ in }, showSheet: {}, quit: {})
                    try await Self.save(menu, "second-menu-\(name)", into: folder)
                }
                if scene == .complete {
                    let off = DemoBackend(scene: .turnedOff)
                    let places = Places(
                        first: AppModel(backend: off, mac: mac),
                        second: AppModel(
                            place: .second,
                            backend: DemoBackend(
                                scene: .complete, configuration: try DemoData.configuration(),
                                first: off), mac: mac))
                    await places.refresh()
                    try await saveMenu(places, "turned-off-same-name")
                } else {
                    try await saveMenu(places, scene.rawValue)
                }
                let settings = SettingsModel(backend: first, mac: mac)
                let second = SettingsModel(backend: backend, mac: mac)
                await settings.load()
                await second.load()
                try await window(
                    SettingsView(
                        model: settings, app: places.first, second: second,
                        changePlace: { _ in }, height: 1240), .settings,
                    "second-settings-\(scene.rawValue)", into: folder)
                if scene != .complete { continue }
                try await Self.save(
                    RemovePlaceView(app: places.second, close: {}), "second-remove", into: folder)
                let restore = RestoreModel(backups: backend, mac: mac)
                await restore.load()
                try await window(
                    RestoreView(model: restore, name: places.second.restoreName), .restore,
                    "second-restore", into: folder)
                second.isEnteringKeys = true
                try await Self.save(
                    KeysView(model: second, app: places.second), "second-keys", into: folder)
                second.forgetKeys()
                second.editSizeLimit()
                try await Self.save(
                    SizeLimitView(model: second, name: places.second.name), "second-size-limit",
                    into: folder)
                second.closeSizeLimit()
                let done = RestoreModel(
                    backups: backend, mac: mac,
                    work: .done(.complete, URL(filePath: "\(mac.home)/Desktop/Restored")))
                try await window(
                    RestoreView(model: done, name: places.second.name), .restore,
                    "second-restore-done", into: folder)
                let versions = VersionsModel(
                    path: "\(mac.home)/Documents/Contract.pdf", backups: backend,
                    snapshots: restore.snapshots ?? [], words: { mac.words(for: $0) })
                restore.versions = versions
                try await window(
                    RestoreView(model: restore, name: places.second.name), .restore,
                    "second-versions", into: folder)
            }

            let change = SetupModel(
                place: .second, backend: DemoBackend(scene: .complete, delay: .zero, first: first),
                first: first, mac: mac, isChange: true)
            try await save(change, "change")

            // As high as a small screen, and all of it.
            for (name, scene, height) in [
                ("both-incomplete", DemoScene.incomplete, 800.0),
                ("both-incomplete-high-screen", .incomplete, .infinity),
                ("sheet-reminder", .sheetReminder, 800),
            ] {
                let places = Places(
                    first: AppModel(backend: DemoBackend(scene: scene), mac: mac),
                    second: AppModel(
                        place: .second,
                        backend: DemoBackend(
                            scene: scene, configuration: try DemoData.onServer(sizeLimit: 1)),
                        mac: mac))
                await places.refresh()
                await places.first.lookAtSheetQuestion()
                let menu = MenuView(
                    places: places, open: { _, _ in }, showSheet: {}, quit: {}, maxHeight: height)
                try await Self.save(menu, "second-menu-\(name)", into: folder)
            }
        }

        private static func settings(into folder: URL) async throws {
            let backend = DemoBackend(scene: .complete, delay: .zero)
            let model = SettingsModel(backend: backend, mac: DemoMac())
            let app = AppModel(backend: backend, mac: DemoMac())
            await app.refresh()
            await model.load()
            try await save(TurnOffView(app: app, close: {}), "settings-turn-off", into: folder)
            let off = AppModel(backend: DemoBackend(scene: .turnedOff), mac: DemoMac())
            await off.refresh()
            for (name, app) in [("on", app), ("off", off)] {
                let view = TurnOffSection(app: app).padding(28).frame(width: 580)
                try await save(view, "settings-end-\(name)", into: folder)
            }
            try await save(CreditsView(close: {}), "credits", into: folder)
            let credits = try Credits.load()
            for file in credits.others.map(\.file) + [Credits.ownLicence] {
                try await save(
                    CreditsView(shown: file, close: {}),
                    "credits-\(file.replacing(".txt", with: "").lowercased())", into: folder)
            }
            try await save(
                CreditsView(credits: .failure(Credits.Missing()), close: {}),
                "credits-problem", into: folder)
            try await window(
                SettingsView(model: model, app: app, changePlace: { _ in }), .settings, "settings",
                into: folder)
            try await save(
                NeverBackedUpView(model: model, close: {}), "settings-never", into: folder)
            await model.setScope(.everything)
            try await window(
                SettingsView(model: model, app: app, changePlace: { _ in }), .settings,
                "settings-everything",
                into: folder)
            await model.showSheet()
            if let sheet = model.sheet {
                try await save(
                    RecoverySheetView(model: model, sheet: sheet), "settings-sheet", into: folder)
            }
            model.isEnteringKeys = true
            model.typedKey = "abcd-efgh"
            await model.saveKeys(for: app)
            try await save(KeysView(model: model, app: app), "settings-keys", into: folder)

            var cloud = try DemoData.onServer(sizeLimit: 500_000_000_000)
            cloud.destination = .s3(
                try .init(
                    endpoint: "https://s3.eu-central-1.example.com", bucket: "anna-backup",
                    prefix: "a/rather/long/path/to/the/backups/of/this/mac", region: "eu-central-1")
            )
            let s3 = SettingsModel(
                backend: DemoBackend(scene: .complete, configuration: cloud, delay: .zero),
                mac: DemoMac())
            await s3.load()
            try await window(
                SettingsView(model: s3, app: app, changePlace: { _ in }, height: 1040), .settings,
                "settings-s3", into: folder)
            s3.isEnteringKeys = true
            try await save(KeysView(model: s3, app: app), "settings-keys-s3", into: folder)

            let server = SettingsModel(
                backend: DemoBackend(
                    scene: .complete, configuration: try DemoData.onServer(sizeLimit: nil),
                    delay: .zero), mac: DemoMac())
            await server.load()
            func saveServer(_ name: String) async throws {
                try await window(
                    SettingsView(model: server, app: app, changePlace: { _ in }, height: 1040),
                    .settings,
                    "settings-\(name)", into: folder)
            }
            try await saveServer("no-limit")
            server.editSizeLimit()
            while server.isMeasuring { await Task.yield() }
            try await save(SizeLimitView(model: server), "settings-new-limit", into: folder)
            await server.saveSizeLimit()
            try await saveServer("limit")
            let measuring = SettingsModel(
                backend: DemoBackend(
                    scene: .complete, configuration: try DemoData.onServer(sizeLimit: nil),
                    delay: .seconds(600)), mac: DemoMac())
            await measuring.load()
            measuring.editSizeLimit()
            try await save(
                SizeLimitView(model: measuring), "settings-new-limit-measuring", into: folder)
            measuring.closeSizeLimit()

            let empty = SettingsModel(backend: backend, mac: DemoMac())
            await empty.load()
            await empty.include(Set(empty.leftOut))
            await empty.leaveOut(paths: ["/Volumes/Other"])
            try await window(
                SettingsView(model: empty, app: app, changePlace: { _ in }), .settings,
                "settings-problem",
                into: folder)

            let many = SettingsModel(
                backend: DemoBackend(scene: .complete, delay: .seconds(600)), mac: DemoMac())
            await many.load()
            await many.leaveOut(
                paths: (1...9).map {
                    "\(DemoData.home)/Documents/A folder with a name that is far too long for one line of this window \($0)"
                })
            let asking = Task { await many.setScope(.everything) }
            while !many.isAskingForFolders { await Task.yield() }
            try await window(
                SettingsView(model: many, app: off, changePlace: { _ in }), .settings,
                "settings-asking",
                into: folder)
            many.stopAsking()
            await asking.value
        }

        private static func versions(into folder: URL) async throws {
            let mac = DemoMac()
            func save(
                _ file: String, _ name: String, scene: DemoScene = .complete,
                delay: Duration = .zero, change: (inout FileVersions) -> Void = { _ in }
            ) async throws {
                let backend = DemoBackend(scene: scene, delay: delay)
                let restore = RestoreModel(backups: backend, mac: mac)
                await restore.load()
                let path = "\(mac.home)/\(file)"
                var found = DemoData.versions(of: path, in: restore.snapshots ?? [])
                change(&found)
                let model = VersionsModel(
                    path: path, backups: backend, snapshots: restore.snapshots ?? [],
                    words: { mac.words(for: $0) },
                    search: delay == .zero ? .done(found) : .running(nil))
                model.selected = found.versions.first?.snapshot.id
                restore.versions = model
                try await window(
                    RestoreView(model: restore), .restore, "versions-\(name)", into: folder)
            }
            try await save("Documents/Contract.pdf", "list")
            try await save("Documents/Contract.pdf", "searching", delay: .milliseconds(400))
            try await save("Virtual Machines/Linux.img", "may-be-unusable")
            try await save("Documents/Contract.pdf", "damaged", scene: .damaged) {
                $0.unsearched = 2
            }
            try await save("Documents/Contract.pdf", "none") { $0.versions = [] }
        }

        /// The restore window for an item that was chosen in Finder.
        private static func fromFinder(into folder: URL) async throws {
            let mac = DemoMac()
            let selection = try DemoData.configuration().selection
            for (name, path, isFolder, hasTwo) in [
                ("folder", "\(mac.home)/Documents", true, false),
                ("folder-two-places", "\(mac.home)/Documents", true, true),
                ("missing-folder", DemoData.deletedFolder, true, false),
                ("outside", "/Volumes/Films/Holiday.mov", false, false),
                ("versions-two-places", "\(mac.home)/Documents/Contract.pdf", false, true),
                ("left-out", "\(mac.home)/Downloads/Tickets.pdf", false, false),
            ] {
                let backend = DemoBackend(scene: .complete, delay: .zero)
                let restore = RestoreModel(
                    backups: backend, mac: mac, item: .init(path: path, isFolder: isFolder),
                    selection: selection)
                await restore.load()
                if name == "left-out" {
                    restore.versions = VersionsModel(
                        path: path, backups: backend, snapshots: [], words: { mac.words(for: $0) },
                        search: .done(.init(versions: [], unsearched: 0)))
                }
                let others = [OtherPlace(name: "backup.example.com", open: {})]
                try await window(
                    RestoreView(
                        model: restore, name: hasTwo ? "Backup Disk" : nil, place: "Backup Disk",
                        others: hasTwo ? others : []), .restore, "finder-\(name)", into: folder)
            }
        }

        private static func restore(into folder: URL) async throws {
            func save(_ model: RestoreModel, _ name: String) async throws {
                try await window(
                    RestoreView(model: model), .restore, "restore-\(name)", into: folder)
            }
            let mac = DemoMac()
            let model = RestoreModel(backups: DemoBackend(scene: .complete), mac: mac)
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
                backups: DemoBackend(scene: .complete, delay: .zero), mac: mac)
            await incomplete.load()
            if let snapshot = incomplete.snapshots?[1] {
                await incomplete.open(snapshot)
                await incomplete.restore([mac.home], from: snapshot, into: URL(filePath: mac.home))
            }
            try await save(incomplete, "done-incomplete-backup")

            let damaged = RestoreModel(backups: DemoBackend(scene: .damaged), mac: mac)
            await damaged.load()
            try await save(damaged, "damaged-backup")

            let missing = RestoreModel(backups: DemoBackend(scene: .diskMissing), mac: mac)
            await missing.load()
            try await save(missing, "disk-missing")

            let place = URL(
                filePath: "/Users/anna/Desktop/Restored by Backfetch 2026-12-28 at 14.30.05")
            let unfinished = RestoreResult.unfinished(place)
            for (name, work) in [
                ("getting-ready", RestoreModel.Work.running(nil)),
                ("running", .running(DemoData.restoreProgress(0.6))),
                ("done", .done(.complete, place)), ("stopped", .stopped(unfinished)),
                ("failed", .failed("The new folder could not be created.")),
                (
                    "missing-files",
                    .done(
                        .incomplete(
                            missed: [
                                .init(
                                    path: "\(mac.home)/Documents/Contract.pdf",
                                    reason: "It was not restored.")
                            ], reason: nil), place)
                ),
            ] {
                try await save(
                    RestoreModel(backups: DemoBackend(scene: .complete), mac: mac, work: work), name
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
