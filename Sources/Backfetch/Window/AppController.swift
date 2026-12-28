import AppKit
import BackfetchCore
import SwiftUI

/// The menu bar app: the dog, the menu below it, and the windows.
@MainActor
final class AppController: NSObject, NSApplicationDelegate {
    private let model: AppModel
    private let mac: any Mac
    private let backend: any Backend
    private let popover = NSPopover()
    private var statusItem: NSStatusItem?
    private var dog: DogPlayer?
    private var windows: [AppWindow: NSWindow] = [:]
    private var setup: SetupModel?
    /// Belongs to the settings window.
    private weak var settings: SettingsModel?

    init(backend: any Backend, mac: any Mac) {
        self.backend = backend
        self.mac = mac
        model = AppModel(backend: backend, mac: mac)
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
        let content = NSHostingController(
            rootView: MenuView(
                model: model, open: { [weak self] in self?.open($0) },
                showSheet: { [weak self] in self?.showSheet() },
                quit: { NSApp.terminate(nil) }))
        content.sizingOptions = .preferredContentSize
        popover.contentViewController = content
        popover.behavior = .transient
        // So that the arrow gets our colour too.
        popover.hasFullSizeContent = true
        popover.delegate = self

        Task {
            await model.refresh()
            followModel()
            model.watch()
            if model.state == .known(.notSetUp) { open(.setup) }
        }
    }

    /// Opening the app again, for example in Finder, shows the menu.
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if model.needsSetup { open(.setup) } else { showMenu() }
        Task { await model.repairJob() }
        return false
    }

    /// Shows in the menu bar what the model says, now and after each change.
    private func followModel() {
        withObservationTracking {
            dog?.play(model.dog)
            // How macOS shows that something is off.
            statusItem?.button?.appearsDisabled = model.isTurnedOff && !model.needsAttention
            statusItem?.button?.setAccessibilityLabel(model.iconLabel)
            statusItem?.button?.toolTip = model.iconLabel
        } onChange: { [weak self] in
            // Called before the change, so look again right after it.
            Task { @MainActor in self?.followModel() }
        }
    }

    // MARK: Menu

    @objc private func toggleMenu() {
        if popover.isShown { popover.close() } else { showMenu() }
    }

    private func showMenu() {
        guard let button = statusItem?.button else { return }
        model.menuChanged(isOpen: true)
        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    @objc private func askToQuit() {
        if !popover.isShown { showMenu() }
        model.isAskingToQuit = true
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

    private func open(_ kind: AppWindow) {
        popover.close()
        NSApp.activate()
        if let window = windows[kind] {
            window.makeKeyAndOrderFront(nil)
            return
        }
        let window = NSWindow(title: kind.title, content: view(for: kind))
        window.isReleasedWhenClosed = false
        window.delegate = self
        // The settings are higher than a small screen, and scroll.
        if let room = NSScreen.main?.visibleFrame.height, window.frame.height > room {
            window.setContentSize(NSSize(width: window.frame.width, height: room))
        }
        window.center()
        windows[kind] = window
        window.makeKeyAndOrderFront(nil)
    }

    /// Shows the recovery sheet as the settings do, after Touch ID or the password.
    private func showSheet() {
        open(.settings)
        Task { await settings?.showSheet() }
    }

    /// Shows existing backups that were opened in setup. Setup can begin again from the menu.
    private func restore(from backups: any StoredBackups) {
        windows[.setup]?.close()
        windows[.restore]?.close()
        model.showInRestore(backups)
        open(.restore)
    }

    private func view(for kind: AppWindow) -> AnyView {
        switch kind {
        case .setup:
            let setup = SetupModel(
                backend: backend, mac: mac, isChange: !model.needsSetup,
                onOpen: { [weak self] in self?.restore(from: $0) },
                onFinish: { [model] in await model.setupFinished(jobProblem: $0) })
            self.setup = setup
            return AnyView(
                SetupView(model: setup) { [weak self] in self?.windows[.setup]?.performClose(nil) })
        case .details:
            return AnyView(
                DetailsView(model: model, settings: SettingsModel(backend: backend, mac: mac)))
        case .restore:
            return AnyView(RestoreView(model: model.restore))
        case .settings:
            let settings = SettingsModel(backend: backend, mac: mac)
            self.settings = settings
            return AnyView(
                SettingsView(
                    model: settings,
                    app: model,
                    changePlace: { [weak self] in
                        // It would go on showing the old place.
                        self?.windows[.settings]?.close()
                        self?.open(.setup)
                    }))
        }
    }
}

extension AppController: NSWindowDelegate, NSPopoverDelegate {
    /// The next time, the window begins afresh. That also forgets a key that was on the screen.
    func windowWillClose(_ notification: Notification) {
        guard let closed = notification.object as? NSWindow else { return }
        if closed === windows[.setup] {
            setup?.cancel()
            setup = nil
        }
        if closed === windows[.restore] { model.restoreWindowClosed() }
        closed.contentViewController = nil
        windows = windows.filter { $0.value !== closed }
    }

    func popoverDidClose(_ notification: Notification) { model.menuChanged(isOpen: false) }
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
