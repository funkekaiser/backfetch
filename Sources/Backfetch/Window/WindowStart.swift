import AppKit
import BackfetchCore

/// The menu bar app.
@MainActor
enum WindowStart {
    /// Runs until the user quits.
    static func run() -> Never {
        #if DEBUG
            Demo.runIfAsked(arguments: CommandLine.arguments)
        #endif
        guard let backend = liveBackend() else {
            fputs(
                "The Backfetch app is not finished. A development build shows made-up data with --demo.\n",
                stderr)
            exit(EXIT_FAILURE)
        }
        run(backend: backend, mac: RealMac())
    }

    /// The backend that makes real backups. Not built yet.
    private static func liveBackend() -> (any Backend)? { nil }

    static func run(backend: any Backend, mac: any Mac) -> Never {
        let app = NSApplication.shared
        let controller = AppController(backend: backend, mac: mac)
        app.delegate = controller
        // Only in the menu bar, not in the Dock.
        app.setActivationPolicy(.accessory)
        // The app does not keep its delegate itself.
        withExtendedLifetime(controller) { app.run() }
        exit(EXIT_SUCCESS)
    }
}
