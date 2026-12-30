import BackfetchTestSupport
import Foundation
import Testing

@testable import BackfetchEngine

struct JSONStoreTests {
    private let scratch: Scratch
    private let folder: URL
    private let store: JSONStore

    init() throws {
        scratch = try Scratch()
        folder = scratch.url.appending(path: "Backfetch")
        store = try JSONStore(folder: folder)
    }

    private func mode(_ url: URL) throws -> Int? {
        try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
    }

    @Test func readsBackWhatItWrote() throws {
        try store.write(["a": 1], to: "x.json")
        try store.write(["ü": 2], to: "x.json")
        // Opening an existing folder must not disturb it.
        let again = try JSONStore(folder: folder)
        #expect(try again.read([String: Int].self, from: "x.json") == ["ü": 2])
    }

    @Test func onlyTheUserHasAccess() throws {
        try scratch.write("{}", to: "Backfetch/x.json")
        try store.write([1], to: "x.json")
        #expect(try mode(folder) == 0o700)
        #expect(try mode(folder.appending(path: "x.json")) == 0o600)
    }

    @Test func aMissingFileIsNotAnError() throws {
        #expect(try store.read([Int].self, from: "x.json") == nil)
    }

    /// For example a link to a disk that is not connected. "Missing" would look like a new Mac.
    @Test func aLinkThatLeadsNowhereIsNotAMissingFile() throws {
        let nowhere = scratch.url.appending(path: "nowhere").path
        try FileManager.default.createSymbolicLink(
            atPath: folder.appending(path: "x.json").path, withDestinationPath: nowhere)
        #expect(throws: UnreadableFile.self) { try store.read([Int].self, from: "x.json") }

        let link = scratch.url.appending(path: "link")
        try FileManager.default.createSymbolicLink(
            atPath: link.path, withDestinationPath: nowhere)
        #expect(throws: POSIXFailure.self) { try JSONStore(folder: link) }
    }

    @Test func aFileInThePlaceOfTheFolderIsAnError() throws {
        try scratch.write("", to: "file")
        #expect(throws: POSIXFailure.self) {
            try JSONStore(folder: scratch.url.appending(path: "file"))
        }
    }

    @Test(arguments: ["", "{", "[1, 2", #"["text"]"#])
    func aDamagedFileIsAnErrorAndStaysAsItIs(content: String) throws {
        try scratch.write(content, to: "Backfetch/x.json")
        #expect(throws: UnreadableFile.self) { try store.read([Int].self, from: "x.json") }
        let file = folder.appending(path: "x.json")
        #expect(try String(contentsOf: file, encoding: .utf8) == content)
    }

    @Test func aFileThatMayNotBeReadIsAnError() throws {
        try store.write([1], to: "x.json")
        let path = folder.appending(path: "x.json").path
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
        #expect(throws: UnreadableFile.self) { try store.read([Int].self, from: "x.json") }
    }

    /// Readers must see the old or the new file, so it has to be replaced, not rewritten.
    @Test func replacesTheFileInOneStep() throws {
        try store.write(["old"], to: "x.json")
        let reader = try FileHandle(forReadingFrom: folder.appending(path: "x.json"))
        try store.write(["new"], to: "x.json")
        let seen = try JSONDecoder().decode([String].self, from: reader.readToEnd() ?? Data())
        #expect(seen == ["old"])
    }

    @Test func aFailedWriteLeavesNothingBehind() throws {
        // A folder in the place of the file makes the last step fail.
        try scratch.write("", to: "Backfetch/x.json/inside")
        #expect(throws: POSIXFailure.self) { try store.write([1], to: "x.json") }
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["x.json"])
    }
}
