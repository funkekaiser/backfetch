import AppKit
import BackfetchCore
import SwiftUI
import Testing

@testable import Backfetch

/// The window with the missed files, if there are very many of them.
@MainActor
struct LongListTests {
    private let backend = TestBackend()
    private let mac = TestMac()

    private func model(missed count: Int) async throws -> (AppModel, [MissedItem]) {
        let missed = (0..<count).map { index in
            MissedItem(
                path:
                    "\(mac.home)/Documents/Folder \(index / 100)/A file with a long name \(index).pages",
                reason: index % 3 == 0 ? "open: operation not permitted" : "no answer \(index)")
        }
        await backend.set(.idle(.after((.now, .incomplete(missed: missed)))))
        await backend.set(try DemoData.configuration())
        let model = AppModel(backend: backend, mac: mac)
        await model.refresh()
        return (model, missed)
    }

    /// All of this takes a few tenths of a second. If SwiftUI makes all rows and not only the visible ones, it is
    /// most of a minute.
    @Test func aListWithFiftyThousandFilesDoesNotFreeze() async throws {
        let (model, missed) = try await model(missed: 50_000)
        let settings = SettingsModel(backend: backend, mac: mac)
        await settings.load()
        let window = NSWindow(
            contentViewController: NSHostingController(
                rootView: DetailsView(model: model, settings: settings)))
        defer { window.contentViewController = nil }
        func draw() {
            window.layoutIfNeeded()
            window.displayIfNeeded()
            RunLoop.main.run(until: .now)
        }
        window.setContentSize(.init(width: 580, height: 511))
        draw()
        func scrollViews(in view: NSView) -> [NSScrollView] {
            (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
        }
        let content = try #require(window.contentView)
        let scroll = try #require(scrollViews(in: content).last)
        let list = try #require(scroll.documentView)
        // Room for each of them.
        #expect(list.bounds.height > 50_000 * 40)

        let clock = ContinuousClock()
        let scrolling = clock.measure {
            for part in [0.25, 0.5, 0.75, 1, 0] {
                let end = list.bounds.height - scroll.contentView.bounds.height
                scroll.contentView.scroll(to: .init(x: 0, y: end * part))
                scroll.reflectScrolledClipView(scroll.contentView)
                draw()
            }
        }
        let leavingOut = await clock.measure {
            await settings.leaveOut(paths: [missed[0].path])
            draw()
        }
        #expect(settings.leftOut.contains(missed[0].path))
        #expect(scrolling < .seconds(5) && leavingOut < .seconds(5), "\(scrolling), \(leavingOut)")
    }

    @Test func theWindowSaysHowManyThereAre() async throws {
        #expect(
            try await model(missed: 50_000).0.missedFilesText.hasPrefix(
                "50,000 files or folders were not backed up properly. Backfetch tries again with"))
        #expect(
            try await model(missed: 1).0.missedFilesText.hasPrefix("1 file or folder was not"))
    }
}
