import Foundation
import Testing

@testable import BackfetchCore

struct SnapshotListingTests {
    private func node(_ path: String, type: String = "file", rest: String = "") -> String {
        #"{"name":"x","type":"\#(type)","path":"\#(path)","mtime":"2026-01-02T03:04:05Z"\#(rest),"#
            + #""message_type":"node","struct_type":"node"}"#
    }
    private let time = Date(timeIntervalSince1970: 1_767_323_045)

    @Test func readsFilesFoldersAndOthers() throws {
        #expect(
            try BackedUpItem(line: node("/a/b", rest: #","size":7"#))
                == BackedUpItem(path: "/a/b", kind: .file, size: 7, modified: time))
        #expect(try BackedUpItem(line: node("/a/empty"))?.size == 0)
        #expect(
            try BackedUpItem(line: node("/a", type: "dir"))
                == BackedUpItem(path: "/a", kind: .folder, size: nil, modified: time))
        #expect(try BackedUpItem(line: node("/a/l", type: "symlink"))?.kind == .other)
    }

    @Test func otherLinesAreNoFilesButABrokenEntryIsAnError() throws {
        #expect(try BackedUpItem(line: "a warning") == nil)
        #expect(try BackedUpItem(line: #"{"message_type":"snapshot","paths":["/a"]}"#) == nil)
        #expect(throws: DecodingError.self) {
            try BackedUpItem(line: #"{"message_type":"node","path":"/a"}"#)
        }
        #expect(throws: DecodingError.self) {
            try BackedUpItem(line: node("/a").replacing("2026-01-02", with: "yesterday"))
        }
    }

    @Test(arguments: [
        ("/a/b", "/a", true), ("/a/b/c", "/a", false), ("/a", "/a", false), ("/ab/c", "/a", false),
        ("/a", "/", true), ("/a/b", "/", false),
        // The two ways to write an umlaut are two folders for restic.
        ("/\u{FC}/b", "/u\u{308}", false),
    ])
    func knowsWhatIsDirectlyInAFolder(path: String, folder: String, isIn: Bool) {
        let item = BackedUpItem(path: path, kind: .file, size: 0, modified: time)
        #expect(item.isDirectly(in: folder) == isIn)
    }

    @Test func readsHowFarARestoreHasGot() {
        let line =
            #"{"message_type":"status","percent_done":0.5,"total_files":14,"files_restored":3,"#
            + #""total_bytes":100,"bytes_restored":50}"#
        #expect(
            RestoreProgress(line: line)
                == RestoreProgress(filesDone: 3, totalFiles: 14, bytesDone: 50, totalBytes: 100))
        #expect(RestoreProgress(line: #"{"message_type":"status"}"#)?.filesDone == 0)
        #expect(RestoreProgress(line: line.replacing("status", with: "summary")) == nil)
        #expect(RestoreProgress(line: "a warning") == nil)
        let total = RestoreProgress(line: line)?.totalBytes
        #expect(
            RestoreProgress.totalBytes(
                ofDryRun: ["a warning", line, line.replacing("status", with: "summary")]) == total)
        #expect(RestoreProgress.totalBytes(ofDryRun: [#"{"message_type":"summary"}"#]) == 0)
        #expect(RestoreProgress.totalBytes(ofDryRun: [line]) == nil)
    }
}
