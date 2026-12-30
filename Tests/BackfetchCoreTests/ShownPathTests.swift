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

    /// Terminal would obey them, so the name of a file or the answer of a server could hide other lines.
    @Test func showsControlCharactersInsteadOfUsingThem() {
        for (text, expected) in [
            ("\(home)/a\u{1B}[2K\u{1B}[1Ab", "~/a\u{FFFD}[2K\u{FFFD}[1Ab"),
            ("a\rb\u{8}c\u{7F}d\u{9B}2K\0", "a\u{FFFD}b\u{FFFD}c\u{FFFD}d\u{FFFD}2K\u{FFFD}"),
            // Messages have several lines.
            ("\(home)/a\n\tb", "~/a\n\tb"),
            ("\(home)/u\u{308} 👩‍👩‍👧 a\u{200F}", "~/u\u{308} 👩‍👩‍👧 a\u{200F}"),
        ] {
            #expect(Array(shown(text, home: home).utf8) == Array(expected.utf8))
        }
    }

    @Test func aNameStaysOnOneLine() {
        #expect(onOneLine("a\nb\rc\u{2028}d\u{85}e") == "a\u{FFFD}b\u{FFFD}c\u{FFFD}d\u{FFFD}e")
        #expect(Array(onOneLine("u\u{308} \t👩‍👩‍👧\u{200F}").utf8) == Array("u\u{308} \t👩‍👩‍👧\u{200F}".utf8))
    }

    @Test func shortensAllPathsInAMessage() {
        #expect(
            shown(
                "No answer: “\(home)/Music”, “\(iCloud)/com~apple~CloudDocs”.\nopen \(home)/a: denied",
                home: home)
                == "No answer: “~/Music”, “iCloud Drive”.\nopen ~/a: denied")
    }
}
