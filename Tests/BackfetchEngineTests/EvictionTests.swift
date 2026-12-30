import BackfetchCore
import BackfetchTestSupport
import Darwin
import Foundation
import Testing

@testable import BackfetchEngine

/// Never calls the real eviction. The file flag and the call are replaced.
struct EvictionTests {
    private let scratch: Scratch
    private let evicted = Lines()

    init() throws { scratch = try Scratch() }

    /// Records a file as iCloud-only and then "downloads" it, as a backup would.
    private func downloadedFile() throws -> ICloudFile {
        try scratch.createICloudOnlyFile("a \u{fc}")
        let file = try #require(try scratch.scan().files.first)
        try scratch.setICloudOnly("a \u{fc}", false)
        return file
    }

    private func eviction(
        _ evict: @escaping @Sendable (URL) throws -> Void = { chflags($0.path, iCloudStandInFlag) }
    ) -> Eviction {
        var eviction = Eviction()
        eviction.system = .standIn
        eviction.evict = { [evicted] url in
            evicted.add(url.path)
            try evict(url)
        }
        return eviction
    }

    @Test func evictsAFileThatTheBackupDownloaded() throws {
        let file = try downloadedFile()
        #expect(eviction().run(file) == .evicted)
        #expect(evicted.all == [file.path])
    }

    @Test func neverEvictsAFileThatWasLocal() throws {
        var file = try downloadedFile()
        file.state.isICloudOnly = false
        #expect(eviction().run(file) == .skipped(.wasLocal))
        #expect(evicted.all.isEmpty)
    }

    @Test func neverEvictsAChangedFile() throws {
        let file = try downloadedFile()
        var time = [timeval(tv_sec: 1, tv_usec: 0), timeval(tv_sec: 1, tv_usec: 0)]
        #expect(utimes(file.path, &time) == 0)
        #expect(eviction().run(file) == .skipped(.changed))
        #expect(evicted.all.isEmpty)
    }

    @Test func neverEvictsWhatTookTheFilesPlace() throws {
        let file = try downloadedFile()
        #expect(unlink(file.path) == 0)
        #expect(eviction().run(file) == .skipped(.deleted))
        #expect(symlink("/etc/hosts", file.path) == 0)
        #expect(eviction().run(file) == .skipped(.changed))
        #expect(evicted.all.isEmpty)
    }

    @Test func leavesAFileThatWasNeverDownloaded() throws {
        let file = try downloadedFile()
        try scratch.setICloudOnly("a \u{fc}", true)
        #expect(eviction().run(file) == .skipped(.alreadyICloudOnly))
        #expect(evicted.all.isEmpty)
    }

    /// The call gets a URL, in which these characters have a meaning of their own.
    @Test(arguments: ["100%25", "a#b", "a?b", "a:b", "~", "line\nbreak", " edges ", "back\\slash"])
    func evictsExactlyTheNamedFile(name: String) throws {
        try scratch.createICloudOnlyFile(name)
        let file = try #require(try scratch.scan().files.first)
        try scratch.setICloudOnly(name, false)
        let eviction = eviction { url in
            let path = url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } }
            #expect(path == file.path)
            chflags(file.path, iCloudStandInFlag)
        }
        #expect(eviction.run(file) == .evicted)
    }

    @Test func aFileDeletedDuringTheEvictionIsNotAFailure() throws {
        let file = try downloadedFile()
        #expect(eviction { _ in unlink(file.path) }.run(file) == .skipped(.deleted))
    }

    @Test func doesNotTrustAReportedSuccess() throws {
        let file = try downloadedFile()
        #expect(
            eviction { _ in }.run(file) == .failed(reason: "macOS did not remove the local copy."))
    }

    @Test func reportsAnError() throws {
        let file = try downloadedFile()
        let outcome = eviction { _ in throw CocoaError(.ubiquitousFileUnavailable) }.run(file)
        #expect(
            outcome
                == .failed(reason: CocoaError(.ubiquitousFileUnavailable).localizedDescription))
    }

    @Test func aFileThatCannotBeCheckedIsNotEvicted() throws {
        let file = try downloadedFile()
        chmod(scratch.url.path, 0)
        defer { chmod(scratch.url.path, 0o755) }
        #expect(eviction().run(file) == .failed(reason: "lstat: Permission denied"))
        #expect(evicted.all.isEmpty)
    }
}
