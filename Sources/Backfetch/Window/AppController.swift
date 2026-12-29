import AppKit
import BackfetchCore
import SwiftUI

/// The menu bar app: the dog, the menu below it, and the windows.
@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    private let places: Places
    private let mac: any Mac
    private let newVersion: NewVersion
    private let popover = NSPopover()
    private lazy var menu = NSHostingController(rootView: menuView(on: NSScreen.main))
    private var statusItem: NSStatusItem?
    private var dog: DogPlayer?
    private var windows: [OpenWindow: NSWindow] = [:]
    private var setups: [Place: SetupModel] = [:]
    private lazy var finderService = FinderService { [weak self] in self?.showVersions(of: $0) }
    /// Belongs to the settings window.
    private weak var settings: SettingsModel?

    /// The windows about one place can be open for each.
    private struct OpenWindow: Hashable {
        var kind: AppWindow
        var place: Place
    }

    init(backend: any PlaceBackend, second: any PlaceBackend, mac: any Mac, newVersion: NewVersion)
    {
        self.mac = mac
        self.newVersion = newVersion
        places = Places(
            first: AppModel(backend: backend, mac: mac),
            second: AppModel(place: .second, backend: second, mac: mac))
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

        Task {
            await places.refresh()
            followModels()
            places.watch()
            if places.first.state == .known(.notSetUp) { open(.setup) }
            // Finder may have started the app for a call, which arrives now.
            mac.offer(finderService)
        }
        newVersion.watch()
    }

    /// Opening the app again, for example in Finder, shows the menu.
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if places.first.needsSetup { open(.setup) } else { showMenu() }
        Task { await places.repairJobs() }
        return false
    }

    /// Shows in the menu bar what the models say, now and after each change.
    private func followModels() {
        withObservationTracking {
            dog?.play(places.dog)
            // How macOS shows that something is off.
            statusItem?.button?.appearsDisabled = places.isDimmed
            statusItem?.button?.setAccessibilityLabel(places.iconLabel)
            statusItem?.button?.toolTip = places.iconLabel
        } onChange: { [weak self] in
            // Called before the change, so look again right after it.
            Task { @MainActor in self?.followModels() }
        }
    }

    // MARK: Menu

    @objc private func toggleMenu() {
        if popover.isShown { popover.close() } else { showMenu() }
    }

    private func showMenu() {
        guard let button = statusItem?.button else { return }
        places.menuChanged(isOpen: true)
        // Each screen has its own height.
        menu.rootView = menuView(on: button.window?.screen)
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    private func menuView(on screen: NSScreen?) -> MenuView {
        MenuView(
            places: places, open: { [weak self] in self?.open($0, $1) },
            showSheet: { [weak self] in self?.showSheet() },
            quit: { NSApp.terminate(nil) }, newVersion: newVersion,
            // The arrow takes some of it, and there is a little space below.
            maxHeight: (screen?.visibleFrame.height ?? 800) - 40)
    }

    @objc private func askToQuit() {
        if !popover.isShown { showMenu() }
        places.first.isAskingToQuit = true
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

    private func open(_ kind: AppWindow, _ place: Place = .first) {
        popover.close()
        NSApp.activate()
        let id = OpenWindow(kind: kind, place: place)
        if let window = windows[id] {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let title = title(of: kind, place)
        let window = NSWindow(title: title, content: view(for: kind, place, title: title))
        window.isReleasedWhenClosed = false
        window.delegate = self
        // The settings are higher than a small screen, and scroll.
        if let room = NSScreen.main?.visibleFrame.height, window.frame.height > room {
            window.setContentSize(NSSize(width: window.frame.width, height: room))
        }
        window.center()
        windows[id] = window
        window.makeKeyAndOrderFront(nil)
    }

    /// Shows the recovery sheet as the settings do, after Touch ID or the password.
    private func showSheet() {
        open(.settings)
        Task { await settings?.showSheet() }
    }

    /// Shows existing backups that were opened in the setup of this place. Setup can begin again from the menu.
    private func restore(from backups: any StoredBackups, _ place: Place) {
        window(.setup, place)?.close()
        window(.restore, .first)?.close()
        places.showInRestore(backups)
        open(.restore)
    }

    /// Shows the earlier versions of an item from Finder, first in the first place.
    private func showVersions(of path: String) {
        Task {
            // A disk or server that does not answer must not hold up the app.
            let item = await Task.detached { [home = mac.home] in
                FinderItem(at: path, home: home)
            }.value
            if let place = places.searchable.first?.place {
                await show(item, from: place)
            } else {
                open(.setup)
            }
        }
    }

    private func show(_ item: FinderItem, from place: Place) async {
        let model = places[place]
        let selection = (try? await model.backend.settings())?.selection
        if !model.keepsRestore {
            window(.restore, place)?.close()
            model.showInRestore(item, selection: selection)
        }
        open(.restore, place)
    }

    private func window(_ kind: AppWindow, _ place: Place) -> NSWindow? {
        windows[OpenWindow(kind: kind, place: place)]
    }

    private func title(of kind: AppWindow, _ place: Place) -> String {
        switch kind {
        case .setup where place == .second: "Second Backup Place"
        case .details: places[place].name.map { "\(kind.title): \($0)" } ?? kind.title
        case .restore: places[place].restoreTitle
        case .setup, .settings: kind.title
        }
    }

    private func view(for kind: AppWindow, _ place: Place, title: String) -> AnyView {
        let model = places[place]
        let backend = model.backend
        switch kind {
        case .setup:
            let setup = SetupModel(
                place: place, backend: backend, first: places.first.backend, mac: mac,
                isChange: !model.needsSetup,
                onOpen: { [weak self] in self?.restore(from: $0, place) },
                onFinish: { await model.setupFinished(jobProblem: $0) })
            setups[place] = setup
            return AnyView(
                SetupView(model: setup, title: title) { [weak self] in
                    self?.window(.setup, place)?.performClose(nil)
                })
        case .details:
            return AnyView(
                DetailsView(
                    model: model, settings: SettingsModel(backend: backend, mac: mac), title: title
                ))
        case .restore:
            // Only for an item from Finder, for which nobody has chosen a place.
            let others = model.restore.item.map { item in
                places.searchable.filter { $0.place != place }.map { other in
                    OtherPlace(name: other.restoreName ?? "") { [weak self] in
                        Task { await self?.show(item, from: other.place) }
                    }
                }
            }
            return AnyView(
                RestoreView(
                    model: model.restore, name: model.restoreName, place: model.searchedPlace,
                    others: others ?? []))
        case .settings:
            let settings = SettingsModel(backend: backend, mac: mac)
            self.settings = settings
            return AnyView(
                SettingsView(
                    model: settings,
                    app: model,
                    second: SettingsModel(backend: places.second.backend, mac: mac),
                    changePlace: { [weak self] in
                        // It would go on showing the old place.
                        self?.window(.settings, .first)?.close()
                        self?.open(.setup, $0)
                    }))
        }
    }
}

extension AppController: NSWindowDelegate, NSPopoverDelegate {
    /// The next time, the window begins afresh. That also forgets a key that was on the screen.
    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow else { return }
        guard let id = windows.first(where: { $0.value === closed })?.key else { return }
        if id.kind == .setup { setups.removeValue(forKey: id.place)?.cancel() }
        if id.kind == .restore { places[id.place].restoreWindowClosed() }
        closed.contentViewController = nil
        windows[id] = nil
    }

    func popoverDidClose(_ notification: Notification) { places.menuChanged(isOpen: false) }
}

extension AppWindow {
    /// The name of the window.
    var title: String {
        switch self {
        case .setup: "Set Up Backfetch"
        case .details: "Details"
        case .restore: "Restore"
        case .settings: "Backfetch Settings"
        }
    }
}
