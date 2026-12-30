import Foundation

/// A temporary folder that disappears with the test.
package final class Scratch: Sendable {
    package let url: URL

    package init(isOnStartupDisk: Bool = false) throws {
        // scripts/test.sh makes a disk in memory for them.
        let disk = ProcessInfo.processInfo.environment["TEST_DISK"].map { URL(filePath: $0) }
        let parent = isOnStartupDisk ? nil : disk
        url = (parent ?? FileManager.default.temporaryDirectory)
            .appending(path: "backfetch-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    deinit {
        // What a shared folder leaves is protected.
        let shares = url.appending(path: "shares")
        for path in (try? FileManager.default.subpathsOfDirectory(atPath: shares.path)) ?? []
        where path.hasSuffix("/mount") {
            chmod(shares.appending(path: path).deletingLastPathComponent().path, 0o700)
        }
        try? FileManager.default.removeItem(at: url)
    }

    package func path(of path: String) -> String { url.path + "/" + path }

    package func write(_ text: String, to path: String) throws {
        try write(Data(text.utf8), to: path)
    }

    private func write(_ data: Data, to path: String) throws {
        let file = url.appending(path: path)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: file)
    }

    /// Replaces what is there, also a link.
    @discardableResult
    package func writeScript(_ script: String, to path: String) throws -> URL {
        let file = url.appending(path: path)
        try? FileManager.default.removeItem(at: file)
        try write("#!/bin/sh\n\(script)\n", to: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }

    /// Cannot be compressed or deduplicated.
    package func writeRandomFile(_ path: String, megabytes: Int) throws {
        let random = try FileHandle(forReadingFrom: URL(filePath: "/dev/urandom"))
        try write(try random.read(upToCount: megabytes * 1_000_000) ?? Data(), to: path)
    }

    /// Creates a file that takes no space on the disk but a while to read: restic manages a few
    /// gigabytes per second at most.
    package func createSparseFile(_ path: String, gigabytes: Int) throws {
        try write("", to: path)
        guard truncate(self.path(of: path), off_t(gigabytes) * 1_000_000_000) == 0 else {
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
    }

    /// Puts an empty repository in this folder. restic opens it in milliseconds, instead of spending half a
    /// second of computing time on the password each time. The password is "test-password" or a recovery key that
    /// repeats "test".
    package func createQuickRepository(at path: String? = nil) throws {
        let fixture = URL(filePath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "BackfetchEngineTests/Fixtures/quick-repository")
        // A test may have mounted a disk there.
        let repo = path.map { URL(filePath: $0) } ?? url.appending(path: "repo")
        for folder in ["data", "index", "locks", "snapshots"] {
            try FileManager.default.createDirectory(
                at: repo.appending(path: folder), withIntermediateDirectories: true)
        }
        for item in ["config", "keys"] {
            try FileManager.default.copyItem(
                at: fixture.appending(path: item), to: repo.appending(path: item))
        }
    }
}
