import AppKit
import BackfetchCore
import SwiftUI

/// The menu bar app: the dog, the menu below it, and the windows.
@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    private let app: AppModel
    private let mac: any Mac
    private let newVersion: NewVersion
    private let popover = NSPopover()
    private lazy var menu = NSHostingController(rootView: menuView(on: NSScreen.main))
    private var statusItem: NSStatusItem?
    private var dog: DogPlayer?
    private var windows: [AppWindow: NSWindow] = [:]
    /// What the setup window shows, while it is open.
    private(set) var setup: SetupModel?
    private lazy var finderService = FinderService { [weak self] in self?.showVersions(of: $0) }
    /// Brings a window to the front. Only tests have their own.
    var show: (NSWindow) -> Void = { $0.makeKeyAndOrderFront(nil) }
    /// What is chosen in the settings window, while it is open.
    private var choice: DestinationChoice?

    init(backend: any Backend, mac: any Mac, newVersion: NewVersion) {
        self.mac = mac
        self.newVersion = newVersion
        app = AppModel(backend: backend, mac: mac)
    }

    // MARK: Start

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = mainMenu()
        let item = NSStatusBar.system.statusItem(withLength: DogPose.size.width + 8)
        item.button?.target = self
        item.button?.action = #selector(toggleMenu)
        statusItem = item
        dog = DogPlayer(
            reducesMotion: { [mac] in mac.reducesMotion },
            show: { [weak item] image in item?.button?.image = image })
        menu.sizingOptions = .preferredContentSize
        popover.contentViewController = menu
        popover.behavior = .transient
        // So that the arrow gets our colour too.
        popover.hasFullSizeContent = true
        popover.delegate = self

        Task { await app.backend.removeOldVolumes() }
        Task {
            await app.refresh()
            followModel()
            app.watch()
            if app.state == .notSetUp { open(.setup) }
            // Finder may have started the app for a call, which arrives now.
            mac.offer(finderService)
        }
        newVersion.watch()
    }

    /// Opening the app again, for example in Finder, shows the menu.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if app.needsSetup { open(.setup) } else { showMenu() }
        Task { await app.repairJobs() }
        return false
    }

    /// At logout, or when another program asks. The other programs end too, so nobody is asked about files that they still
    /// have open. From our menu, everything is ejected already.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard app.browse.hasVolumes else { return .terminateNow }
        Task {
            await app.browse.removeAll()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Shows in the menu bar what the model says, now and after each change.
    private func followModel() {
        withObservationTracking {
            dog?.play(app.dog)
            // How macOS shows that something is off.
            statusItem?.button?.appearsDisabled = app.isDimmed
            statusItem?.button?.setAccessibilityLabel(app.iconLabel)
            statusItem?.button?.toolTip = app.iconLabel
            closeOldDetails()
        } onChange: { [weak self] in
            // Called before the change, so look again right after it.
            Task { @MainActor in self?.followModel() }
        }
    }

    /// Closes the windows about destinations that were removed.
    private func closeOldDetails() {
        let ids = app.destinations.map(\.id)
        for case (.details(let id), let window) in windows where !ids.contains(id) {
            // Not now, because closing it changes what is being followed.
            Task { window.close() }
        }
    }

    // MARK: Menu

    @objc private func toggleMenu() {
        if popover.isShown { popover.close() } else { showMenu() }
    }

    private func showMenu() {
        guard let button = statusItem?.button else { return }
        app.menuChanged(isOpen: true)
        // Each screen has its own height.
        menu.rootView = menuView(on: button.window?.screen)
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func menuView(on screen: NSScreen?) -> MenuView {
        MenuView(
            app: app, open: { [weak self] in self?.open($0) },
            showSheet: { [weak self] in self?.showSheet() },
            quit: { [weak self] in self?.quit() }, newVersion: newVersion,
            // The arrow takes some of it, and there is a little space below.
            maxHeight: (screen?.visibleFrame.height ?? 800) - 40)
    }

    @objc private func askToQuit() {
        if !popover.isShown { showMenu() }
        app.isAskingToQuit = true
    }

    private func quit() {
        Task {
            if await app.prepareToQuit() {
                NSApp.terminate(nil)
            } else if !popover.isShown {
                showMenu()
            }
        }
    }

    /// Not visible in a menu bar app, but copying, pasting and closing windows with the keyboard need it.
    private func mainMenu() -> NSMenu {
        let app = NSMenu()
        app.addItem(withTitle: "Quit Backfetch", action: #selector(askToQuit), keyEquivalent: "q")
            .target = self
        let edit = NSMenu(title: "Edit")
        for (title, action, key) in [
            ("Undo", Selector(("undo:")), "z"), ("Cut", #selector(NSText.cut), "x"),
            ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste), "v"),
            ("Select All", #selector(NSText.selectAll), "a"),
        ] {
            edit.addItem(withTitle: title, action: action, keyEquivalent: key)
        }
        let window = NSMenu(title: "Window")
        window.addItem(
            withTitle: "Close", action: #selector(NSWindow.performClose), keyEquivalent: "w")
        let main = NSMenu()
        for menu in [app, edit, window] {
            main.addItem(withTitle: menu.title, action: nil, keyEquivalent: "").submenu = menu
        }
        return main
    }

    // MARK: Windows

    func open(_ kind: AppWindow) {
        popover.close()
        NSApp.activate()
        // One that is finished has nothing to go on with.
        if kind == .setup, setup?.step == .done { windows[.setup]?.close() }
        if kind == .restore { app.restore.open(app.destinations) }
        if kind == .browse {
            app.browse.open(app.destinations)
            // They are in Finder already.
            if app.browse.work == .done { return }
        }
        if let window = windows[kind] {
            show(window)
            return
        }
        let window = NSWindow(title: title(of: kind), content: view(for: kind))
        window.isReleasedWhenClosed = false
        window.delegate = self
        // The settings are higher than a small screen, and scroll.
        if let room = NSScreen.main?.visibleFrame.height, window.frame.height > room {
            window.setContentSize(NSSize(width: window.frame.width, height: room))
        }
        window.center()
        windows[kind] = window
        show(window)
    }

    /// Shows the only recovery sheet as the settings do, after Touch ID or the password.
    private func showSheet() {
        open(.settings)
        choice?.update(app)
        Task { await choice?.settings?.showSheet() }
    }

    /// Asks where other backups are than those of this Mac.
    func openExistingBackups() {
        // A setup that is already past its first page has no such choice.
        windows[.setup]?.close()
        open(.setup)
        setup?.chooseExisting(true)
    }

    /// Shows existing backups that were opened in the setup. Setup can begin again from the menu.
    private func restore(from backups: any StoredBackups) {
        windows[.setup]?.close()
        app.restore.open(backups)
        open(.restore)
    }

    /// Shows the earlier versions of an item from Finder.
    private func showVersions(of path: String) {
        Task {
            // A disk or server that does not answer must not hold up the app.
            let item = await Task.detached { [home = mac.home] in
                FinderItem(at: path, home: home)
            }.value
            if app.destinations.isEmpty {
                open(.setup)
            } else {
                app.restore.open(item, selection: app.settings?.selection, app.destinations)
                open(.restore)
            }
        }
    }

    private func title(of kind: AppWindow) -> String {
        switch kind {
        case .setup: SetupModel.title(hasSettings: app.settings != nil)
        case .details(let id):
            app.hasSeveral
                ? app.destinations.first { $0.id == id }.map { "Details: \($0.name)" } ?? kind.title
                : kind.title
        case .browse, .restore, .settings: kind.title
        }
    }

    private func view(for kind: AppWindow) -> AnyView {
        switch kind {
        case .setup:
            let setup = SetupModel(
                backend: app.backend, mac: mac, current: app.settings, isAfterDamage: app.isDamaged,
                onChooseExisting: { [weak self] in
                    // First, because it would stay in the window, and the key would be typed for nothing.
                    if self?.app.restore.isOccupied == true { self?.open(.restore) }
                },
                onOpen: { [weak self] in self?.restore(from: $0) },
                onFinish: { [app] in await app.added($0.id, jobProblem: $0.jobProblem) })
            self.setup = setup
            return AnyView(
                SetupView(model: setup) { [weak self] in
                    self?.windows[.setup]?.performClose(nil)
                })
        case .details(let id):
            guard let destination = app.destinations.first(where: { $0.id == id }) else {
                return AnyView(EmptyView())
            }
            return AnyView(
                DetailsView(
                    model: destination, settings: SettingsModel(app),
                    title: title(of: kind)))
        case .restore:
            return AnyView(
                RestoreWindow(app: app) { [weak self] in self?.openExistingBackups() })
        case .browse:
            return AnyView(
                BrowseWindow(
                    app: app, model: app.browse,
                    openSettings: { [weak self] in self?.open(.settings) },
                    close: { [weak self] in self?.windows[.browse]?.performClose(nil) }))
        case .settings:
            let choice = DestinationChoice()
            self.choice = choice
            return AnyView(
                SettingsView(
                    model: SettingsModel(app), choice: choice,
                    add: { [weak self] in self?.open(.setup) }))
        }
    }
}

extension AppController: NSWindowDelegate, NSPopoverDelegate {
    /// The next time, the window begins afresh. That also forgets a key that was on the screen.
    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow else { return }
        guard let id = windows.first(where: { $0.value === closed })?.key else { return }
        switch id {
        case .setup:
            setup?.cancel()
            setup = nil
        case .settings: choice = nil
        case .browse: app.browse.close()
        case .restore: app.restore.close()
        case .details: break
        }
        closed.contentViewController = nil
        windows[id] = nil
    }

    func popoverDidClose(_ notification: Notification) { app.menuChanged(isOpen: false) }
}

extension AppWindow {
    /// The name of the window.
    var title: String {
        switch self {
        case .setup: "Set Up Backfetch"
        case .details: "Details"
        case .browse: "Browse Backups"
        case .restore: "Restore"
        case .settings: "Backfetch Settings"
        }
    }
}
