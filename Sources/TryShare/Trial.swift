import BackfetchCore
import BackfetchEngine
import Foundation

/// What was typed in. It is only in memory and in one entry of the Keychain.
struct Access: Codable {
    var host: String
    var port: Int?
    var share: String
    var user: String
    var password: String
    var folder = OwnFolder()

    private static let store = KeychainStore(service: "app.backfetch.test.share")
    private static let account = "connection"

    /// Four lines: server, shared folder, user name, password.
    init(lines: [String]) throws {
        guard lines.count == 4, !lines[3].isEmpty else { throw InvalidInput() }
        (host, share, user, password) = (lines[0], lines[1], lines[2], lines[3])
        if let match = host.wholeMatch(of: /([^:]+):([0-9]+)/) {
            (host, port) = (String(match.1), Int(match.2))
        }
        _ = try place("app")
    }

    func place(_ part: String) throws -> Destination.Share {
        try .init(
            host: host, port: port, share: share, folder: "\(folder.name)/\(part)", user: user)
    }

    func save() throws {
        try Self.store.add(
            String(decoding: JSONEncoder().encode(self), as: UTF8.self), for: Self.account)
    }

    static func saved() throws -> Access? {
        try store.secret(for: account).map {
            try JSONDecoder().decode(Access.self, from: Data($0.utf8))
        }
    }

    static func forget() throws { try store.remove(account) }

    /// Without what was typed in. For reasons in the report, which can come from macOS or restic.
    func hidingNames(in text: String) -> String {
        [password, host, share, user].filter { !$0.isEmpty }.reduce(text) { text, secret in
            let secret = NSRegularExpression.escapedPattern(for: secret)
            return text.replacingOccurrences(
                of: "(?<![\\p{L}\\p{N}])\(secret)(?![\\p{L}\\p{N}])", with: "…",
                options: [.regularExpression, .caseInsensitive])
        }
    }
}

struct InvalidInput: Error, CustomStringConvertible {
    var description: String {
        "The server, the shared folder, the user name or the password is missing."
    }
}

/// One whole backup with made-up files to the server, and what came of each step.
struct Trial {
    let access: Access
    /// "app" or "job". Also the name of a folder on the server.
    let part: String
    /// Where the made-up files and the restored ones are, on this Mac.
    let work: URL
    let restic: URL

    static func parent() throws -> URL {
        try ShareMount.usualParent().deletingLastPathComponent()
            .appending(path: "app.backfetch.test.shares")
    }

    func run() throws {
        let place = try access.place(part)
        var limits = ShareLimits()
        // Time to read a question of macOS.
        limits.firstLook = 5 * 60
        var mount = try step("Connected to the shared folder") {
            try ShareMount.connect(
                to: place, password: access.password, in: Self.parent(), limits: limits)
        }
        defer { mount.disconnect() }
        say("       Now macOS may ask you something. The test goes on after your answer.")
        try step("Made a folder on the server") {
            if part == "app" { try access.folder.make(on: mount) }
            try mount.makeFolder()
        }
        if let space = mount.space() {
            say(
                "       The server says that \(Self.gigabytes(space.free)) of \(Self.gigabytes(space.size)) are free."
            )
        } else {
            say("NOTE   The server does not say how much space it has.")
        }

        let source = work.appending(path: "files")
        try makeFiles(in: source)
        let id = try step("Made a place for backups") { try repository(on: mount).create() }
        try step("Backed up made-up files") {
            let exit = try repository(on: mount).restic.run(
                ["backup", "--json", source.path], onLine: { _ in })
            guard exit.code == 0 else { throw Unexpected("restic ended with code \(exit.code).") }
        }
        if mount.wasInterrupted { say("NOTE   The connection was interrupted during the backup.") }
        mount = try step("Disconnected, and connected again") {
            try mount.renewed(password: access.password)
        }
        let snapshot = try step("Found the backup over the new connection") {
            guard try repository(on: mount).open() == id,
                let snapshot = try repository(on: mount).snapshots().first
            else { throw Unexpected("The backup is not there.") }
            return try repository(on: mount).confirm(snapshotID: snapshot.id)
        }
        try step("Checked the backups") { try repository(on: mount).check() }
        let restored = work.appending(path: "restored")
        try step("Restored the files, and they are the same") {
            _ = try repository(on: mount).restore([source.path], from: snapshot.id, into: restored)
            guard
                FileManager.default.contentsEqual(
                    atPath: source.path, andPath: restored.path + source.path)
            else { throw Unexpected("The restored files are not the same.") }
        }
        try step("Disconnected") {
            guard mount.disconnect() else {
                throw Unexpected("The shared folder could not be disconnected normally.")
            }
        }
    }

    /// Removes our folder on the server.
    static func cleanUp(_ access: Access) throws {
        let mount = try ShareMount.connect(
            to: access.place("app"), password: access.password, in: parent())
        defer { mount.disconnect() }
        try access.folder.remove(on: mount)
    }

    private func repository(on mount: ShareMount) -> Repository {
        var runner = ResticRunner(
            executable: restic, repository: mount.repository, password: "only-for-made-up-files",
            cacheDirectory: work.appending(path: "cache"))
        runner.share = mount
        return Repository(restic: runner)
    }

    private func makeFiles(in folder: URL) throws {
        let letters = folder.appending(path: "Letters für Zoë")
        try FileManager.default.createDirectory(at: letters, withIntermediateDirectories: true)
        for number in 1...200 {
            try Data("Made-up letter number \(number)\n".utf8)
                .write(to: letters.appending(path: "Letter \(number).txt"))
        }
        for number in 1...5 {
            var random = SystemRandomNumberGenerator()
            let bytes = (0..<500_000).map { _ in random.next() }
            try bytes.withUnsafeBytes { Data($0) }
                .write(to: folder.appending(path: "Picture \(number).dat"))
        }
    }

    // MARK: - Report

    private func step<T>(_ what: String, _ body: () throws -> T) throws -> T {
        let start = ContinuousClock.now
        do {
            let result = try body()
            let seconds = start.duration(to: .now) / .seconds(1)
            say(
                "OK     \(what) (\(seconds.formatted(.number.precision(.fractionLength(1)))) seconds)"
            )
            return result
        } catch {
            say("FAILED \(what). \(access.hidingNames(in: Self.words(error)))")
            throw Told()
        }
    }

    private func say(_ text: String) { TryShare.say(text) }

    static func words(_ error: any Error) -> String {
        switch error {
        case let problem as ShareProblem: "Reason: \(problem.textInSetup)"
        default: "Reason: \(error)"
        }
    }

    private static func gigabytes(_ bytes: Int64) -> String {
        "\((Double(bytes) / 1e9).formatted(.number.precision(.fractionLength(1)))) GB"
    }
}

/// The report has the reason already.
struct Told: Error {}

struct Unexpected: Error, CustomStringConvertible {
    var description: String
    init(_ description: String) { self.description = description }
}
