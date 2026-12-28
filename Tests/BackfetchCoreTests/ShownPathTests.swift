import Testing

@testable import BackfetchCore

struct ShownPathTests {
    private let home = "/Users/anna"
    private let iCloud = "/Users/anna/Library/Mobile Documents"

    @Test func shortensPathsInTheHomeFolder() {
        for (path, text) in [
            (home, "~"), ("\(home)/Köln [1]/a.txt", "~/Köln [1]/a.txt"),
            ("\(iCloud)/com~apple~CloudDocs", "iCloud Drive"),
            ("\(iCloud)/com~apple~CloudDocs/Holiday film.mov", "iCloud Drive/Holiday film.mov"),
            // Nothing says what the user calls this app.
            ("\(iCloud)/iCloud~md~obsidian/a", "~/Library/Mobile Documents/iCloud~md~obsidian/a"),
        ] {
            #expect(shown(path, home: home) == text)
        }
    }

    @Test func leavesOtherPathsAsTheyAre() {
        for path in [
            "/", "/Volumes/Disk/Backfetch", "/Users/annabel/a", "/Users/anna 2/a",
            "/Volumes/Disk/Restored\(home)/a", "\(iCloud)/com~apple~CloudDocs2/a", "",
        ] {
            #expect(!shown(path, home: home).contains("iCloud Drive"))
            #expect(
                shown(path, home: home)
                    == path.replacing("\(iCloud)", with: "~/Library/Mobile Documents"))
        }
    }

    @Test func shortensAllPathsInAMessage() {
        #expect(
            shown(
                "No answer: “\(home)/Music”, “\(iCloud)/com~apple~CloudDocs”.\nopen \(home)/a: denied",
                home: home)
                == "No answer: “~/Music”, “iCloud Drive”.\nopen ~/a: denied")
    }
}
