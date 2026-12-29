import BackfetchCore
import Foundation
import Testing

@testable import Backfetch

struct StartTests {
    private static let id = UUID()

    @Test(
        arguments: [
            ([], .window), (["-NSDocumentRevisionsDebugMode", "YES"], .window), (["Run"], .window),
            // Never a window, whatever comes after it. Jobs of older versions still start the program like this.
            (["run"], .job(nil)), (["run", "second"], .job(nil)),
            (["run", id.uuidString], .job(id)),
            (["cli"], .terminal([])),
            (["cli", "run", "cli"], .terminal(["run", "cli"])),
        ] as [([String], Start)])
    func theFirstArgumentDecides(arguments: [String], start: Start) {
        #expect(Start(arguments: arguments) == start)
    }
}
