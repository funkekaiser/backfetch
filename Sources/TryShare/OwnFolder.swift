import BackfetchCore
import BackfetchEngine
import Foundation

/// The folder that this tool makes on the server, and the only one that it removes there.
struct OwnFolder: Codable, Sendable {
    /// Made up for each run. Also in a file in the folder.
    var id = UUID()
    var name: String { "Backfetch Test \(id.uuidString.prefix(8))" }

    private static let marker = "made-by-backfetch-share-test"
    /// Somebody may have to answer a question of macOS first.
    private static let limit: TimeInterval = 5 * 60

    /// Makes it. Fails if there is one with this name.
    func make(on mount: ShareMount) throws {
        let folder = mount.path(of: name)
        try run(mount, "/bin/mkdir", ["--", folder])
        try withMarker { try run(mount, "/bin/cp", ["--", $0, "\(folder)/\(Self.marker)"]) }
    }

    /// Removes it with everything in it, but only if it has our file with our ID. Returns whether it was there.
    @discardableResult
    func remove(on mount: ShareMount) throws -> Bool {
        let folder = mount.path(of: name)
        do {
            try run(mount, "/bin/ls", ["-d", "--", folder])
        } catch ShareProblem.folderMissing {
            return false
        }
        try withMarker { marker in
            let result = try mount.run(
                "/usr/bin/cmp", ["-s", "--", marker, "\(folder)/\(Self.marker)"], limit: Self.limit)
            guard result?.code == 0 else { throw NotOurs(name: name) }
        }
        try run(mount, "/bin/rm", ["-rf", "--", folder])
        return true
    }

    private func run(_ mount: ShareMount, _ program: String, _ arguments: [String]) throws {
        guard let result = try mount.run(program, arguments, limit: Self.limit) else {
            throw ShareProblem.noFirstAnswer
        }
        guard result.code == 0 else { throw ShareProblem(toolErrors: result.errors) }
    }

    private func withMarker(_ body: (_ path: String) throws -> Void) throws {
        let file = FileManager.default.temporaryDirectory
            .appending(path: "backfetch-share-test-\(UUID().uuidString)")
        try Data(id.uuidString.utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        try body(file.path)
    }
}

struct NotOurs: Error, CustomStringConvertible {
    var name: String
    var description: String {
        "The folder “\(name)” in the shared folder does not have our mark, so it was not removed. If you do not need it, "
            + "delete it in Finder."
    }
}
