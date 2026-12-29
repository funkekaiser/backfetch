import Foundation
import Testing

@testable import BackfetchCore

@Suite struct TreeEntryTests {
    private func node(_ fields: String) -> String {
        #"{"nodes":[{"mode":420,"mtime":"2026-12-29T13:42:16.5+01:00",\#(fields)}]}"#
    }

    @Test func readsFilesFoldersAndLinks() throws {
        let file = try #require(
            try TreeEntry.list(
                fromJSON: node(
                    #""name":"a.txt","type":"file","size":3,"content":["00"],"extended_attributes":[{"name":"x","value":"AQI="},{"name":"empty","value":null},{"name":"com.apple.provenance","value":"AQ=="}]"#
                )
            ).first)
        #expect(file.name == Data("a.txt".utf8))
        #expect(file.kind == .file)
        #expect(file.size == 3)
        #expect(file.modified == Date(timeIntervalSince1970: 1_798_548_136.5))
        #expect(!file.isExecutable)
        #expect(
            file.attributes == [
                .init(name: "x", value: Data([1, 2])), .init(name: "empty", value: Data()),
            ])

        let folder = try TreeEntry.list(
            fromJSON: node(#""name":"b","type":"dir","subtree":"00""#))
        #expect(folder.first?.kind == .folder)
        let link = try TreeEntry.list(
            fromJSON: node(#""name":"c","type":"symlink","linktarget":"../ü""#))
        #expect(link.first?.linkTarget == Data("../ü".utf8))
    }

    /// Otherwise a new restic could make files look empty, or hide them.
    @Test(arguments: [
        #""name":"a","type":"file","content":["00"]"#,
        #""name":"a","type":"file","size":3,"content":[]"#,
        #""name":"a","type":"file","size":3"#,
        #""name":"a","type":"file","size":-5"#,
        #""name":"a","type":"new""#,
        #""name":"a","type":"symlink""#,
        #""name":"a/b","type":"dir""#,
        #""name":"..","type":"dir""#,
        #""name":"","type":"dir""#,
        #""name":"\\q","type":"dir""#,
        #""type":"dir""#,
    ])
    func refusesWhatItDoesNotKnow(fields: String) {
        #expect(throws: (any Error).self) { try TreeEntry.list(fromJSON: node(fields)) }
    }

    @Test func leavesOutSockets() throws {
        #expect(try TreeEntry.list(fromJSON: node(#""name":"a","type":"socket""#)).isEmpty)
        #expect(throws: (any Error).self) { try TreeEntry.list(fromJSON: "{}") }
    }

    @Test(arguments: [
        ("plain ü", Data("plain ü".utf8)), (#"Icon\r"#, Data("Icon\r".utf8)),
        (#"a\\b\"c"#, Data(#"a\b"c"#.utf8)), (#"\u202f"#, Data("\u{202F}".utf8)),
        (#"\U0001f600"#, Data("\u{1F600}".utf8)), (#"\xff\x00"#, Data([255, 0])),
    ])
    func undoesQuotes(text: String, name: Data) {
        #expect(TreeEntry.unquoted(text) == name)
    }

    @Test(arguments: [#"\"#, #"\q"#, #"\x1"#, #"\ud800"#])
    func refusesBrokenQuotes(text: String) {
        #expect(TreeEntry.unquoted(text) == nil)
    }
}
