import Foundation
import Testing

@testable import BackfetchCore

struct ExclusionTests {
    private func exclusion(_ text: String) throws -> Exclusion {
        try #require(Exclusion(rawValue: text))
    }

    @Test(arguments: [
        ("/a/b", "/a/b", true),
        ("/a/b", "/a/b/c/d", true),
        ("/a/b", "/a/b/", true),
        ("/a/b", "/a", false),
        ("/a/b", "/a/bc", false),
        ("/a/b", "/a/B", false),
        ("/a/b", "/x/a/b", false),
        ("/a/*/c", "/a/b/c", true),
        ("/a/*/c", "/a/.b/c/d", true),
        ("/a/*/c", "/a/c", false),
        ("/a/*/c", "/a/b/b/c", false),
        ("/a/*", "/a", false),
        ("/a/*", "/a/", false),
        ("/a/*.txt", "/a/b.txt", false),
        ("/a/*.txt", "/a/*.txt", true),
        ("name", "/a/name", true),
        ("name", "/name/b", true),
        ("name", "/a/names", false),
        ("name", "/a/my name", false),
        ("*", "/a/b", false),
        ("\u{fc}", "/a/\u{fc}", true),
        ("\u{fc}", "/a/u\u{308}", false),
    ])
    func matches(rule: String, path: String, expected: Bool) throws {
        #expect(try exclusion(rule).matches(path) == expected)
    }

    /// Each of these could leave out far more than the person meant.
    @Test(arguments: [
        "", "/", "a/b", "/a//b", "/a/", "/a/../b", "/a/.", ".", "..", "/a\0/b", "a\0",
    ])
    func refusesAmbiguousText(text: String) throws {
        #expect(Exclusion(rawValue: text) == nil)
        let json = try JSONEncoder().encode([text])
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode([Exclusion].self, from: json)
        }
    }

    @Test func survivesSaving() throws {
        let json = try JSONEncoder().encode([exclusion("/a/*/c")])
        let decoded = try JSONDecoder().decode([Exclusion].self, from: json)
        #expect(decoded.map(\.rawValue) == ["/a/*/c"])
        #expect(decoded.allSatisfy { $0.matches("/a/b/c") })
    }

    @Test(arguments: [
        ("/a b/*/$c", "/a b/*/$c"),
        ("/*.x/[a]?\\", "/\\*.x/\\[a]\\?\\\\"),
        ("*", "\\*"),
        ("**", "\\*\\*"),
        ("!keep", "\\!keep"),
    ])
    func escapesForRestic(rule: String, pattern: String) throws {
        #expect(try exclusion(rule).resticArguments == ["--exclude", pattern])
    }
}

struct DefaultExclusionTests {
    private let list = DefaultExclusion.all(home: "/Users/example")

    private func isExcluded(_ path: String) -> Bool {
        list.contains { $0.exclusion.matches("/Users/example/" + path) }
    }

    @Test func leavesOutWhatCanBeMadeAgain() {
        for path in [
            ".Trash/old.txt", "Library/Caches/x", "Library/Logs/x",
            "Library/CloudStorage/Dropbox/x",
            "Library/Containers/com.example.app/Data/Library/Caches/x",
            "Library/Group Containers/group.example/Library/Caches/x",
            "Library/Developer/Xcode/DerivedData/x", "Library/Developer/CoreSimulator/Devices/x",
        ] {
            #expect(isExcluded(path), "\(path)")
        }
    }

    /// Losing one of these would hurt, so a wider rule must not catch them by accident.
    @Test func keepsWhatAPersonMightMiss() {
        for path in [
            "Documents/x", "Desktop/Caches/x", "Documents/Logs/x",
            "Pictures/Photos Library.photoslibrary/x",
            "Library/Mobile Documents/com~apple~CloudDocs/x", "Library/Mail/x",
            "Library/Messages/x",
            "Library/Keychains/x", "Library/Preferences/x", "Library/Application Support/x",
            "Library/Application Support/MobileSync/Backup/x", "Library/Calendars/x",
            "Library/Containers/com.example.app/Data/Documents/x",
            "Library/Containers/com.example.app/Data/Library/Application Support/x",
            "Library/Group Containers/group.example/x", "Library/Developer/Xcode/Archives/x",
            "Library/Developer/Xcode/UserData/x", ".ssh/x", ".config/x", ".npmrc",
            "project/node_modules/x",
        ] {
            #expect(!isExcluded(path), "\(path)")
        }
    }

    @Test func aSlashAfterTheHomeFolderMakesNoDifference() {
        #expect(
            DefaultExclusion.all(home: "/Users/example/").map(\.exclusion.rawValue)
                == list.map(\.exclusion.rawValue))
    }

    @Test func everyEntryIsValidInsideTheHomeFolderAndExplained() {
        #expect(list.count == 21)
        for entry in list {
            #expect(entry.exclusion.rawValue.hasPrefix("/Users/example/"))
            #expect(entry.reason.hasSuffix("."))
        }
    }
}
