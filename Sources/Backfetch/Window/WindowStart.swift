import AppKit
import BackfetchCore

/// The menu bar app.
@MainActor
enum WindowStart {
    /// Runs until the user quits.
    static func run() -> Never {
        #if DEBUG
            Demo.runIfAsked(arguments: CommandLine.arguments)
            guard TestSurroundings.current != nil else {
                fputs(
                    "A development build only has windows with made-up data (--demo) or made-up files "
                        + "(scripts/try-out.sh).\n", stderr)
                exit(EXIT_FAILURE)
            }
        #endif
        do {
            let backend = try Live.backend()
            run(
                backend: BridgedBackend(backend: backend, place: .first),
                second: BridgedBackend(backend: backend, place: .second),
                mac: RealMac(home: backend.home, showsNotifications: Live.showsNotifications),
                newVersion: NewVersion(current: AppVersion.number))
        } catch {
            // Without its folder it can do nothing, not even show how things are.
            let alert = NSAlert()
            alert.messageText = "Backfetch cannot start"
            alert.informativeText = words(for: error)
            NSApplication.shared.activate()
            alert.runModal()
            exit(EXIT_FAILURE)
        }
    }

    /// - Parameter second: for the second place, also while there is none.
    static func run(
        backend: any PlaceBackend, second: any PlaceBackend, mac: any Mac, newVersion: NewVersion
    )
        -> Never
    {
        let app = NSApplication.shared
        let controller = AppController(
            backend: backend, second: second, mac: mac, newVersion: newVersion)
        app.delegate = controller
        // Only in the menu bar, not in the Dock.
        app.setActivationPolicy(.accessory)
        // The app does not keep its delegate itself.
        withExtendedLifetime(controller) { app.run() }
        exit(EXIT_SUCCESS)
    }
}
