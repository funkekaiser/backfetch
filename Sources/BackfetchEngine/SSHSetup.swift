import BackfetchCore
import Darwin
import Foundation

/// The files ssh needs for an SFTP destination, all in one folder of our own. restic must run with
/// this folder as its working directory.
public struct SSHSetup: Sendable {
    /// Our folder.
    public var folder: URL

    /// Names the folder. Nothing is created yet.
    public init(folder: URL) { self.folder = folder }

    /// Makes the key for Backfetch if there is none yet, and returns the public half, which the
    /// user adds to the server. An existing key is never replaced, even if it cannot be read.
    public func publicKey() throws -> String {
        let key = folder.appending(path: Destination.SFTP.keyFile)
        if !FileManager.default.fileExists(atPath: key.path) { try makeKey(at: key) }
        // -P "" keeps ssh-keygen from asking in the terminal for a passphrase.
        let result = try Tool.run(
            URL(filePath: "/usr/bin/ssh-keygen"), ["-y", "-P", "", "-f", key.path], timeout: 30)
        guard result.code == 0 else {
            throw SSHProblem(
                "Backfetch cannot read its SSH key. This does not harm the backups you have. Restart the Mac and try "
                    + "again.", details: "ssh-keygen: \(result.errors)")
        }
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Writes the pinned host key.
    ///
    /// - Parameter keyFolder: where our key is, seen from this folder, or nil if it is in it. All servers know the same
    ///   key, but each has a host key of its own.
    func write(for destination: Destination.SFTP, keyFolder: String? = nil) throws {
        if let keyFolder {
            let link = folder.appending(path: Destination.SFTP.keyFile).path
            guard symlink("\(keyFolder)/\(Destination.SFTP.keyFile)", link) == 0 || errno == EEXIST
            else { throw POSIXFailure("symlink") }
        }
        try Data(destination.knownHosts.utf8)
            .write(to: folder.appending(path: Destination.SFTP.knownHostsFile), options: .atomic)
    }

    /// Asks a server for its key. Anyone on the network could answer in its place, so show the
    /// fingerprint to the user, and pin this very value once it is confirmed. Do not ask again.
    public static func scanHostKey(host: String, port: Int) throws -> SSHHostKey {
        try Destination.SFTP.check(host: host, port: port)
        let result = try Tool.run(
            URL(filePath: "/usr/bin/ssh-keyscan"),
            ["-T", "10", "-t", "ed25519,ecdsa,rsa", "-p", "\(port)", host],
            timeout: 30)
        guard let key = SSHHostKey.best(inScan: result.output) else {
            throw SSHProblem(
                "No SSH server answered at \(host), port \(port). Check the address, the port and "
                    + "your network.")
        }
        return key
    }

    private func makeKey(at key: URL) throws {
        // Made next to its final place, so that a crash never leaves half a key there.
        let temporary = folder.appending(path: ".new-key-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: temporary, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: temporary) }
        let new = temporary.appending(path: "key")
        let result = try Tool.run(
            URL(filePath: "/usr/bin/ssh-keygen"),
            ["-q", "-t", "ed25519", "-N", "", "-C", "backfetch", "-f", new.path],
            timeout: 30)
        guard result.code == 0 else {
            throw SSHProblem(
                "Backfetch could not make its SSH key. Check that this Mac has free space, and try again. If that "
                    + "does not help, restart the Mac.", details: "ssh-keygen: \(result.errors)")
        }
        // Fails if a key has appeared in the meantime.
        guard renamex_np(new.path, key.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXFailure("renamex_np")
        }
    }
}

/// Something about the SSH connection that did not work, with an explanation for the user.
public struct SSHProblem: DetailedError, Equatable {
    /// What is wrong and what to do about it.
    public var description: String
    /// What the program of ssh said.
    public var details: String?

    init(_ description: String, details: String? = nil) {
        self.description = description
        self.details = details
    }
}
