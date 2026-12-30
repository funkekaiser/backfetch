import AppKit
import BackfetchCore
import Testing

@testable import Backfetch

/// Which windows come up. The tests do not show them.
@MainActor
struct AppControllerTests {
    /// Otherwise the user would click on "Restore from an Existing Backup…" and see a half-finished setup instead.
    @Test func aHalfFinishedSetupIsNotInTheWayOfRestoring() async throws {
        // Not there yet in the program with the tests.
        _ = NSApplication.shared
        let controller = AppController(
            backend: TestBackend(), mac: TestMac(), newVersion: NewVersion(madeUp: "1.2.3"))
        controller.show = { _ in }
        controller.open(.setup)
        let first = try #require(controller.setup)
        first.pickFolder()
        await first.next()
        #expect(first.step != .destination)

        controller.openExistingBackups()
        let second = try #require(controller.setup)
        #expect(second.step == .destination && second.opensExisting)
        for window in NSApp.windows where window.delegate === controller { window.close() }
        #expect(controller.setup == nil)
    }
}
