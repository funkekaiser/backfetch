import BackfetchCore
import Testing

@testable import Backfetch

struct StartTests {
    @Test(
        arguments: [
            ([], .window), (["-NSDocumentRevisionsDebugMode", "YES"], .window), (["Run"], .window),
            (["run"], .job(.first)), (["run", "second"], .job(.second)),
            (["cli"], .terminal([])),
            (["cli", "run", "cli"], .terminal(["run", "cli"])),
        ] as [([String], Start)])
    func theFirstArgumentDecides(arguments: [String], start: Start) {
        #expect(Start(arguments: arguments) == start)
    }
}
