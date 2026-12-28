import Foundation
import Testing

@testable import BackfetchCore

struct FileVersionTests {
    private let path = "/Users/anna/Letter.txt"

    private func snapshot(_ hour: Int, _ label: String = "complete") -> Snapshot {
        Snapshot(
            id: "\(hour)", time: Date(timeIntervalSince1970: 1_800_000_000 + Double(hour) * 3600),
            host: "mac", paths: ["/Users/anna"], tags: ["backfetch", label])
    }

    /// As restic writes it. The numbers are hours after the time of `snapshot(0)`.
    private func node(modified: Int, changed: Int, size: Int = 5, inode: Int = 7) -> String {
        func time(_ hour: Int) -> String {
            Date(timeIntervalSince1970: 1_800_000_000 + Double(hour) * 3600 - 60)
                .formatted(.iso8601)
        }
        return """
            "type":"file","mtime":"\(time(modified))","ctime":"\(time(changed))","inode":\(inode),"size":\(size)
            """
    }

    private func copies(
        of path: String? = nil, _ found: (Snapshot, String)...
    ) throws -> [FileCopy] {
        let list = found.map { snapshot, node in
            #"{"matches":[{"path":"\#(path ?? self.path)",\#(node)}],"hits":1,"snapshot":"\#(snapshot.id)"}"#
        }
        return try FileCopy.list(
            fromJSON: "[\(list.joined(separator: ","))]", path: path ?? self.path,
            in: found.map(\.0))
    }

    private func ids(_ copies: [FileCopy], _ contents: [String: [String]] = [:]) -> [String] {
        FileCopy.versions(copies, contents: contents).map(\.snapshot.id)
    }

    @Test func showsEachVersionOnceWithItsNewestBackup() throws {
        let copies = try copies(
            (snapshot(4), node(modified: 3, changed: 3)),
            (snapshot(3), node(modified: 3, changed: 3)),
            (snapshot(2), node(modified: 1, changed: 1)),
            (snapshot(1), node(modified: 1, changed: 1)))
        #expect(FileCopy.unclear(in: copies).isEmpty)
        #expect(ids(copies) == ["4", "2"])
    }

    /// The copy in the incomplete one can be bad.
    @Test func prefersACompleteBackup() throws {
        let same = node(modified: 1, changed: 1)
        #expect(
            try ids(copies((snapshot(3, "incomplete"), same), (snapshot(2), same))) == ["2"])
        #expect(
            try ids(
                copies((snapshot(3, "incomplete"), same), (snapshot(2, "incomplete"), same)))
                == ["3"])
    }

    @Test func comparesTheContentsIfOnlyTheCtimeDiffers() throws {
        let copies = try copies(
            (snapshot(5), node(modified: 1, changed: 4)),
            (snapshot(4), node(modified: 1, changed: 4)),
            (snapshot(3), node(modified: 1, changed: 1)))
        #expect(Set(FileCopy.unclear(in: copies).map(\.snapshot.id)).count == 2)
        #expect(ids(copies, ["5": ["a"], "3": ["a"]]) == ["5"])
        #expect(ids(copies, ["5": ["b"], "3": ["a"]]) == ["5", "3"])
        // Unknown contents are not taken for the same.
        #expect(ids(copies, ["5": ["a"]]) == ["5", "3"])
        #expect(ids(copies) == ["5", "3"])
    }

    /// restic saves the new ctime with the old contents if it does not notice a change.
    @Test func doesNotTrustACtimeFromDuringTheBackup() throws {
        let node = node(modified: 1, changed: 5)
        let copies = try copies((snapshot(6), node), (snapshot(5), node), (snapshot(4), node))
        // Changed after the start of the last one.
        #expect(Set(FileCopy.unclear(in: copies).map(\.snapshot.id)).contains("4"))
        #expect(
            ids(copies, ["6": ["new"], "5": ["new"], "4": ["old"]]) == ["6", "4"])
    }

    @Test func timeZonesMakeNoDifference() throws {
        let summer =
            #""type":"file","mtime":"2026-07-01T12:00:00.5+02:00","ctime":"2026-07-01T12:00:00.5+02:00","size":5"#
        let utc =
            #""type":"file","mtime":"2026-07-01T10:00:00.5Z","ctime":"2026-07-01T10:00:00.5Z","size":5"#
        #expect(try ids(copies((snapshot(2), summer), (snapshot(1), utc))) == ["2"])
    }

    @Test func readsTheContentsFromTheFolder() throws {
        let node = node(modified: 1, changed: 1)
        let copy = try #require(try copies((snapshot(2), node)).first)
        let other = self.node(modified: 1, changed: 1, inode: 8)
        func tree(_ nodes: String...) -> String { "{\"nodes\":[\(nodes.joined(separator: ","))]}" }
        // Also with two names for one file.
        #expect(
            copy.content(
                inTree: tree(
                    #"{"name":"a",\#(node),"content":["x","y"]}"#,
                    #"{"name":"b",\#(other),"content":["z"]}"#,
                    #"{"name":"c",\#(node),"content":["x","y"]}"#)) == ["x", "y"])
        #expect(copy.content(inTree: tree(#"{"name":"b",\#(other),"content":["z"]}"#)) == nil)
        #expect(copy.content(inTree: "damaged") == nil)
    }

    @Test func leavesOutOtherPathsAndRefusesWhatItCannotRead() throws {
        let node = node(modified: 1, changed: 1)
        let one = snapshot(1)
        let composed = "/Users/anna/\u{FC}"
        let decomposed = "/Users/anna/u\u{308}"
        let json =
            #"[{"matches":[{"path":"\#(composed)",\#(node)}],"hits":1,"snapshot":"1"}]"#
        #expect(try FileCopy.list(fromJSON: json, path: composed, in: [one]).count == 1)
        #expect(try FileCopy.list(fromJSON: json, path: decomposed, in: [one]).isEmpty)
        #expect(throws: DecodingError.self) {
            try FileCopy.list(fromJSON: json, path: composed, in: [])
        }
        #expect(throws: DecodingError.self) {
            try copies((one, #""type":"file","mtime":"yesterday""#))
        }
    }

    @Test func namesCopiesThatMayBeUnusable() throws {
        func isMarked(_ path: String, _ label: String, size: Int) throws -> Bool? {
            let copies = try copies(
                of: path, (snapshot(1, label), node(modified: 1, changed: 1, size: size)))
            return FileCopy.versions(copies, contents: [:]).first?.mayBeUnusable
        }
        #expect(try isMarked("/a/Linux.img", "incomplete", size: 10_000_000) == true)
        #expect(try isMarked("/a/Linux.img", "complete", size: 10_000_000) == false)
        #expect(try isMarked("/a/Linux.img", "incomplete", size: 9_999_999) == false)
        #expect(try isMarked("/a/Letter.txt", "incomplete", size: 10_000_000) == false)
    }
}
