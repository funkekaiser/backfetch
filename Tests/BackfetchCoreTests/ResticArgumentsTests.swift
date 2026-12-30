import Foundation
import Testing

@testable import BackfetchCore

struct ResticArgumentsTests {
    /// Each of these protects something, so the whole list is compared.
    @Test func backup() {
        #expect(
            ResticArguments.backup(
                sources: ["/Users/example", "-odd"], host: "mac",
                time: Date(timeIntervalSince1970: 1_800_000_000.9), parent: .snapshot("abc"),
                exclusions: ["--exclude=/Users/example/Library/Caches"], ignoreCtime: true) == [
                    "backup", "--json", "-vv", "--ignore-ctime", "--host", "mac",
                    "--tag", "backfetch", "--time", "2027-01-15 08:00:00", "--read-concurrency",
                    "2", "--parent", "abc",
                    "--exclude=/Users/example/Library/Caches", "--", "/Users/example", "-odd",
                ])
    }

    /// Without "--force", restic would choose a parent by itself, maybe one that is not ours.
    @Test func theFirstBackupHasNoParent() {
        let arguments = ResticArguments.backup(
            sources: ["/a"], host: "mac", time: .now, parent: .nothing, exclusions: [],
            ignoreCtime: false)
        #expect(arguments.contains("--force"))
        #expect(!arguments.contains("--ignore-ctime"))
        #expect(!arguments.contains("--parent"))
        #expect(arguments.suffix(2) == ["--", "/a"])
    }

    /// Without "--forget", which would remove the snapshot itself.
    @Test func reducingLeavesTheSnapshotAlone() {
        #expect(
            ResticArguments.reduce(parent: "abc", excludeFile: "/tmp/e") == [
                "rewrite", "--exclude-file", "/tmp/e", "--new-time", "2000-01-01 00:00:00", "--",
                "abc",
            ])
    }

    @Test func restoreNeverOverwritesAndChecksWhatItWrote() {
        #expect(
            ResticArguments.restore(snapshotID: "abc", includeFile: "/tmp/i", target: "/new") == [
                "restore", "--json", "--verify", "--overwrite", "never",
                "--include-file", "/tmp/i", "--target", "/new", "--", "abc",
            ])
        #expect(
            ResticArguments.restore(
                snapshotID: "abc", includeFile: "/tmp/i", target: "/new", isDryRun: true) == [
                    "restore", "--json", "--dry-run", "--overwrite", "never",
                    "--include-file", "/tmp/i", "--target", "/new", "--", "abc",
                ])
    }
}

struct ResticPatternTests {
    @Test(arguments: [
        ("/a b/ü$", "/a b/ü$"),
        (#"/\*?[x]"#, #"/\\\*\?\[x]"#),
        ("/*\u{301}", "/\\*\u{301}"),
    ])
    func escapesArguments(path: String, pattern: String) {
        #expect(Array(ResticPattern.escape(path).utf8) == Array(pattern.utf8))
    }

    /// "ü" exists in two spellings, and restic only finds the one that is in the snapshot.
    @Test(arguments: [
        ("/\u{FC}/u\u{308}", "/\u{FC}/u\u{308}"),
        ("/$HOME/[a]*", #"/$$HOME/\[a]\*"#),
        ("/a b ", "/a b[ ]"),
        ("/a\u{A0}", "/a[\u{A0}]"),
        ("/a\nb", "/a[^\u{1}-\u{9}\u{B}-\u{10FFFF}]b"),
    ])
    func writesLinesForAPatternFile(path: String, line: String) {
        #expect(Array(ResticPattern.fileLine(for: path).utf8) == Array(line.utf8))
    }

    @Test(arguments: [
        ("/a/b", "/a/b"), ("//a//b/", "/a/b"), ("/", "/"), ("/..a/.b", "/..a/.b"),
        ("/\u{301}a", "/\u{301}a"),
    ])
    func cleansPaths(path: String, clean: String) {
        #expect(ResticPattern.cleanAbsolutePath(path) == clean)
    }

    @Test(arguments: ["", "a/b", "/a/../b", "/a/./b", "/..", "/a\0b"])
    func refusesOtherPaths(path: String) {
        #expect(ResticPattern.cleanAbsolutePath(path) == nil)
    }
}
