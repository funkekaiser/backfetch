import BackfetchCore
import BackfetchEngine
import Foundation
import Synchronization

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
        [password, host, share, user, NSUserName()].filter { !$0.isEmpty }.reduce(text) {
            text, secret in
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
    /// See ``note(in:)``.
    let note: URL
    let restic: URL

    /// An empty file that says that our folder may be on the server.
    static func note(in folder: URL) -> URL { folder.appending(path: "has-folder-on-server") }

    static func parent() throws -> URL {
        try ShareMount.usualParent().deletingLastPathComponent()
            .appending(path: "app.backfetch.test.shares")
    }

    func run() throws {
        let place = try access.place(part)
        var limits = ShareLimits()
        // Time to read a question of macOS.
        limits.firstLook = 5 * 60
        var mount = try step("Connecting to the shared folder") {
            try ShareMount.connect(
                to: place, password: access.password, in: Self.parent(), limits: limits)
        }
        defer { mount.disconnect() }
        if !mount.isLoginConfirmed {
            say(
                "NOTE   macOS already had a login for a server. It can have used that one, so this test does not show whether "
                    + "the user name and the password were right.")
        }
        say("       Now macOS may ask you something. The test goes on after your answer.")
        try step("Making a folder on the server") {
            if part == "app" {
                try Data().write(to: note)
                try access.folder.make(on: mount)
            }
            try mount.makeFolder()
        }
        if let space = mount.space() {
            say(
                "       The server says that \(Self.gigabytes(space.free)) of \(Self.gigabytes(space.size)) are free."
            )
            // Otherwise restic would try for a quarter of an hour.
            guard space.free >= 100_000_000 else {
                say("FAILED \(Self.words(ShareProblem.full))")
                throw Told()
            }
        } else {
            say("NOTE   The server does not say how much space it has.")
        }

        let source = work.appending(path: "files")
        try makeFiles(in: source)
        let id = try step("Making a place for backups") { try repository(on: mount).create() }
        try step("Backing up made-up files") { try backUp(source, to: mount) }
        mount = try step("Disconnecting, and connecting again") {
            try mount.renewed(password: access.password)
        }
        if mount.wasInterrupted { say("NOTE   The connection was interrupted before that.") }
        let snapshot = try step("Looking for the backup over the new connection") {
            guard try repository(on: mount).open() == id,
                let snapshot = try repository(on: mount).snapshots().first
            else { throw Unexpected("The backup is not there.") }
            return try repository(on: mount).confirm(snapshotID: snapshot.id)
        }
        try step("Checking the backups") { try repository(on: mount).check() }
        let restored = work.appending(path: "restored")
        try step("Restoring the files and comparing them") {
            _ = try repository(on: mount).restore([source.path], from: snapshot.id, into: restored)
            guard
                FileManager.default.contentsEqual(
                    atPath: source.path, andPath: restored.path + source.path)
            else { throw Unexpected("The restored files are not the same.") }
        }
        try step("Disconnecting") {
            guard mount.disconnect() else {
                throw Unexpected("The shared folder could not be disconnected normally.")
            }
        }
    }

    private func backUp(_ source: URL, to mount: ShareMount) throws {
        let lines = Mutex<[String]>([])
        let exit = try repository(on: mount).restic.run(
            ["backup", "--json", source.path],
            onLine: { line in lines.withLock { $0.append(line) } }
        )
        if let reason = exit.stopReason { throw Unexpected(reason) }
        guard exit.code == 0 else {
            throw Unexpected(
                Explanation(
                    restic: ResticFailure.reason(in: lines.withLock { $0 }), exitCode: exit.code
                ).full)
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
        say("       \(what) ...")
        let start = ContinuousClock.now
        let hasEnded = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            var pause = 20.0
            while hasEnded.wait(timeout: .now() + pause) == .timedOut {
                TryShare.say(
                    "       Still working after \(Self.seconds(since: start)) seconds. If macOS shows a question, please "
                        + "answer it.")
                pause = 60
            }
        }
        defer { hasEnded.signal() }
        do {
            let result = try body()
            say("OK     \(what) (\(Self.seconds(since: start)) seconds)")
            return result
        } catch {
            say(
                "FAILED \(what) (\(Self.seconds(since: start)) seconds). "
                    + access.hidingNames(in: Self.words(error)))
            throw Told()
        }
    }

    private static func seconds(since start: ContinuousClock.Instant) -> String {
        (start.duration(to: .now) / .seconds(1)).formatted(.number.precision(.fractionLength(1)))
    }

    private func say(_ text: String) { TryShare.say(text) }

    static func words(_ error: any Error) -> String {
        let why = Explanation(error)
        let words = (error as? ShareProblem)?.textInSetup ?? why.words
        return "Reason: \(Explanation(words, details: why.details).full)"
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
