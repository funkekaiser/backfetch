import Foundation

/// The background job.
enum JobStart {
    /// Not built yet. Fails, so that nobody can take it for a backup.
    static func run() -> Never {
        fputs("The background job of Backfetch is not built yet. Nothing was backed up.\n", stderr)
        exit(EXIT_FAILURE)
    }
}
