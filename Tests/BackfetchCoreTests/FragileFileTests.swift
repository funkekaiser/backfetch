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

    @Test func theLimitsPageListsAllOfThem() throws {
        let page = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "docs/limits.md")
        let text = try String(contentsOf: page, encoding: .utf8)
        for name in FragileFile.extensions { #expect(text.contains("`.\(name)`"), "\(name)") }
        #expect(text.contains("\(FragileFile.minimumSize / 1_000_000) MB"))
    }

    /// A download changes only the ctime. A program can set only the other time back.
    @Test(
        arguments: [
            (50, 99, false, false), (50, 101, false, true), (101, 101, false, true),
            (50, 101, true, false), (101, 101, true, true),
        ] as [(Int, Int, Bool, Bool)])
    func whatHasChangedSinceTheStartIsInUse(
        modified: Int, changed: Int, wasInICloud: Bool, isInUse: Bool
    ) {
        let file = FileState(
            size: 5, modified: .init(seconds: modified, nanoseconds: 0),
            changed: .init(seconds: changed, nanoseconds: 0), isRegularFile: true,
            isICloudOnly: false, inode: 3)
        #expect(
            FragileFile.isInUse(
                file, start: Date(timeIntervalSince1970: 100), wasInICloud: wasInICloud) == isInUse)
    }
}
