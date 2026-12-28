import Foundation
import Testing

@testable import BackfetchCore

struct FragileFileTests {
    @Test func theRuleIsNarrow() {
        for path in ["/a/b.dmg", "/a/B.DMG", "/a/vault.hc", "/x.y/disk.qcow2", "/Docker.raw"] {
            #expect(FragileFile.isFragile(path: path, size: 10_000_000), "\(path)")
            #expect(!FragileFile.isFragile(path: path, size: 9_999_999), "\(path)")
        }
        for path in ["/a/app.log", "/a/chat.db", "/a/x.sqlite", "/a.dmg/b", "/dmg", "/a.dmg.txt"] {
            #expect(!FragileFile.isFragile(path: path, size: .max), "\(path)")
        }
    }

    @Test func theReadmeListsAllOfThem() throws {
        let readme = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "README.md")
        let text = try String(contentsOf: readme, encoding: .utf8)
        for name in FragileFile.extensions { #expect(text.contains("`.\(name)`"), "\(name)") }
        #expect(text.contains("\(FragileFile.minimumSize / 1_000_000) MB"))
    }

    private let before = FileState(
        size: 5, modified: .init(seconds: 100, nanoseconds: 7),
        changed: .init(seconds: 200, nanoseconds: 9), isRegularFile: true, isICloudOnly: false,
        inode: 3)

    private func hasChanged(
        wasInICloud: Bool = false, _ change: (inout FileState) -> Void
    ) throws -> Bool {
        let saved = try #require(
            SnapshotFile(
                line: #"{"type":"file","path":"/a","size":5,"inode":3,"#
                    + #""mtime":"1970-01-01T00:01:40.000000007Z","#
                    + #""ctime":"1970-01-01T00:03:20.000000009Z"}"#))
        var now = before
        change(&now)
        return FragileFile.hasChanged(since: saved, now: now, wasInICloud: wasInICloud)
    }

    @Test func everyTraceOfAChangeCounts() throws {
        #expect(try !hasChanged { _ in })
        #expect(try hasChanged { $0.size = 6 })
        #expect(try hasChanged { $0.modified.nanoseconds = 8 })
        #expect(try hasChanged { $0.changed.nanoseconds = 10 })
        #expect(try hasChanged { $0.inode = 4 })
        #expect(try hasChanged { $0.isRegularFile = false })
    }

    /// A download changes the ctime and rounds the time (docs/icloud-findings.md).
    @Test func aDownloadIsNotAChange() throws {
        #expect(
            try !hasChanged(wasInICloud: true) {
                $0.changed.seconds = 900
                $0.modified.nanoseconds = 131
            })
        #expect(try hasChanged(wasInICloud: true) { $0.modified.nanoseconds = 2000 })
        #expect(try hasChanged(wasInICloud: true) { $0.size = 6 })
    }
}
