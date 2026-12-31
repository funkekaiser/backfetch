import Foundation
import Testing

@testable import BackfetchCore

struct SelectionTests {
    private let home = "/Users/example"
    private let library = ["Caches", "Mail", "Mobile Documents", "Preferences", ".hidden"]

    private func isBackedUp(
        _ path: String, _ selection: Selection, library: [String]? = nil
    ) throws -> Bool {
        let (sources, exclusions) = try selection.sourcesAndExclusions(
            home: home, library: library ?? self.library)
        #expect(sources == [home])
        return !exclusions.contains { $0.matches("\(home)/\(path)") }
    }

    @Test(
        arguments: [
            // The choice makes no difference here.
            ("Documents/a", true, true), ("New folder/a", true, true), (".ssh/id", true, true),
            (".config/a", true, true), ("Music/Music/a", true, true),
            ("Projects/Library/a", true, true),
            ("Library/Mobile Documents/com~apple~CloudDocs/a", true, true),
            ("Library/Mobile Documents/iCloud~md~obsidian/Documents/a", true, true),
            (".Trash/a", false, false), (".cache/a", false, false),
            (".npm/_cacache/a", false, false),
            (".cargo/registry/a", false, false), (".cargo/config.toml", true, true),
            ("Library/Mobile Documents/com~apple~CloudDocs/.Trash/a", false, false),
            ("Library/Caches/a", false, false),
            // And here it does.
            ("Library/Mail/a", false, true), ("Library/.hidden", false, true),
            ("Library/Preferences/a", false, true),
        ] as [(String, Bool, Bool)])
    func appliesTheChoice(path: String, inFiles: Bool, withAppData: Bool) throws {
        #expect(try isBackedUp(path, Selection()) == inFiles)
        #expect(try isBackedUp(path, Selection(parts: [.appData])) == withAppData)
    }

    private func read(_ json: String) throws -> Selection {
        try JSONDecoder().decode(Selection.self, from: Data(json.utf8))
    }

    /// A choice that is not understood must not make the backup smaller without a word.
    @Test func aChoiceThatIsMissingOrNotKnownCannotBeRead() throws {
        for json in [
            #"{"leftOut": []}"#, #"{"leftOut": [], "scope": "everything"}"#,
            #"{"leftOut": [], "parts": ["appData", "photos"]}"#,
            #"{"leftOut": [], "parts": "appData"}"#, #"{"parts": []}"#,
        ] {
            #expect(throws: DecodingError.self, "\(json)") { try read(json) }
        }
        #expect(try read(#"{"leftOut": [], "parts": []}"#) == Selection())
        let twice = try read(#"{"leftOut": [], "parts": ["appData", "appData"]}"#)
        #expect(twice == Selection(parts: [.appData]))
    }

    @Test func partsAreSavedInAFixedOrder() throws {
        let all = Selection(parts: Set(Selection.Part.allCases))
        let saved = try JSONSerialization.jsonObject(with: JSONEncoder().encode(all))
        let parts = (saved as? [String: Any])?["parts"] as? [String]
        #expect(parts == Selection.Part.allCases.map(\.rawValue))
    }

    @Test func saysWhySomethingIsLeftOut() throws {
        var selection = Selection()
        try selection.leaveOut("\(home)/Movies", home: home)
        for (path, words) in [
            ("Movies", "in the settings"), ("Movies/a", "in the settings"),
            (".Trash/a", "thrown away"),
            ("Library/CloudStorage/Dropbox/a", "Dropbox"), ("Library/Mail/a", "“App data”"),
        ] {
            let reason = selection.reasonLeftOut("\(home)/\(path)", home: home)
            #expect(reason?.contains(words) == true, "\(path): \(reason ?? "")")
        }
        for path in [
            "Movies 2/a", "Documents/a", "Library", "Library/Mobile Documents",
            "Library/Mobile Documents/com~apple~CloudDocs/a",
        ] {
            #expect(selection.reasonLeftOut("\(home)/\(path)", home: home) == nil)
        }
        selection.parts = [.appData]
        #expect(selection.reasonLeftOut("\(home)/Library/Mail/a", home: home) == nil)
    }

    /// It was made after the folder was read. Too much is no gap.
    @Test func backsUpWhatItDoesNotKnow() throws {
        #expect(try isBackedUp("Library/New/a", Selection()))
        #expect(try !isBackedUp("Library/New/a", Selection(), library: library + ["New"]))
    }

    /// As an exclusion, `*` would take the iCloud folders along.
    @Test func aFolderCalledLikeAWildcardStandsOnlyForItself() throws {
        #expect(try isBackedUp("Library/Mobile Documents/a", Selection(), library: library + ["*"]))
        var selection = Selection()
        #expect(throws: InvalidConfiguration.self) {
            try selection.leaveOut("\(home)/Documents/*", home: home)
        }
        #expect(selection.leftOut.isEmpty)
    }

    @Test func leavesOutAndTakesBack() throws {
        for parts in [[], [.appData]] as [Set<Selection.Part>] {
            var selection = Selection(parts: parts)
            try selection.leaveOut("\(home)/Movies/", home: home)
            try selection.leaveOut("\(home)/Movies", home: home)
            #expect(selection.leftOut == ["\(home)/Movies"])
            #expect(try !isBackedUp("Movies/a", selection))
            #expect(try isBackedUp("Movies 2/a", selection))
            selection.include("\(home)/Movies")
            #expect(try isBackedUp("Movies/a", selection))
        }
    }

    @Test(arguments: ["", "/", "/Library", "/../other"])
    func refusesToLeaveOutMoreThanTheUserCanExpect(path: String) {
        var selection = Selection()
        #expect(throws: InvalidConfiguration.self) {
            try selection.leaveOut(home + path, home: home)
        }
        #expect(selection.leftOut.isEmpty)
    }

    @Test(arguments: ["/Volumes/disk", "/Users/example2/a", "relative"])
    func refusesWhatIsNotInTheHomeFolder(path: String) {
        var selection = Selection()
        #expect(throws: InvalidConfiguration.self) { try selection.leaveOut(path, home: home) }
    }

    /// Every one of them is compared with every file.
    @Test func noExclusionIsThereTwice() throws {
        var selection = Selection()
        try selection.leaveOut("\(home)/.cache/a", home: home)
        let exclusions = try selection.sourcesAndExclusions(home: home, library: library).exclusions
        for (index, exclusion) in exclusions.enumerated() {
            for (other, inner) in exclusions.enumerated() where other != index {
                #expect(!exclusion.matches(inner.rawValue), "\(inner.rawValue)")
            }
        }
    }
}
