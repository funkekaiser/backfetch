import Foundation

/// The menu bar app.
enum WindowStart {
    /// Not built yet, and says so.
    @MainActor
    static func run() -> Never {
        fputs("The Backfetch app is not built yet.\n", stderr)
        exit(EXIT_FAILURE)
    }
}
