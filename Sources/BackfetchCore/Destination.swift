import Foundation

/// Where the backup lives. Holds no secrets.
///
/// Every value is checked when it is created and again when it is read from a file, because parts
/// of it end up in the arguments of restic and ssh.
public enum Destination: Codable, Equatable, Sendable {
    /// A folder on a disk.
    case folder(Folder)
    /// A server reached over SSH.
    case sftp(SFTP)
    /// S3-compatible storage.
    case s3(S3)

    /// Options restic needs for this destination, besides the repository.
    public var resticArguments: [String] {
        switch self {
        case .folder: []
        case .sftp: ["-o", "sftp.args=" + SFTP.sshArguments.joined(separator: " ")]
        // Without a region, restic retries wrong keys for up to 15 minutes.
        case .s3(let s3): ["-o", "s3.region=\(s3.region)"]
        }
    }
}

extension Destination {
    /// Which part of the stored data the next check reads, so that data that has gone bad is found. For
    /// `restic check --read-data-subset`.
    ///
    /// One part after the other and never restic's random choice, because a second check would probably miss
    /// what the first one has found. 256 parts are the most that restic allows.
    ///
    /// - Parameter cleanChecks: from the ``Status``.
    public func checkPart(cleanChecks: Int) -> String {
        let parts =
            switch self {
            // Everything in about three months.
            case .folder: 12
            // Reading takes time there, and may cost money: 4 GB a week for 1 TB, everything in 5 years.
            case .sftp, .s3: 256
            }
        return "\(cleanChecks % parts + 1)/\(parts)"
    }
}

/// Input that cannot be used as a destination, with an explanation for the user.
public struct InvalidDestination: Error, Equatable, CustomStringConvertible {
    /// What is wrong and what to do about it.
    public var description: String

    init(_ description: String) { self.description = description }
}

extension Destination {
    /// A folder on a disk, found again by the disk's UUID and never by a saved `/Volumes` path.
    public struct Folder: Codable, Equatable, Sendable {
        /// The UUID of the volume.
        public let volume: UUID
        /// The folder, relative to the top of the volume. Empty for the top itself.
        public let path: String

        /// Checks and creates it.
        public init(volume: UUID, path: String) throws {
            guard !Check.isAbsolute(path) else {
                throw InvalidDestination("The folder must be given relative to its disk.")
            }
            self.volume = volume
            self.path = try Check.path(path)
        }

        /// Reads and checks it.
        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(
                volume: values.decode(UUID.self, forKey: .volume),
                path: values.decode(String.self, forKey: .path))
        }

        /// The repository as restic writes it, for the folder's present full path.
        public static func repository(at fullPath: String) -> String { "local:" + fullPath }
    }

    /// A folder on a server reached over SSH, with a key made for Backfetch.
    ///
    /// restic must run in the folder that holds the two files named here. ssh cannot be given
    /// full paths, because restic splits the option at spaces.
    public struct SFTP: Codable, Equatable, Sendable {
        /// The login name.
        public let user: String
        /// Host name or IP address.
        public let host: String
        /// Usually 22.
        public let port: Int
        /// The folder. Without a slash at the start it is relative to the login's home folder.
        public let path: String
        /// The only key the server may identify itself with, confirmed by the user.
        public let hostKey: SSHHostKey

        /// Checks and creates it.
        public init(user: String, host: String, port: Int, path: String, hostKey: SSHHostKey) throws
        {
            guard Check.name(user, extra: ".-_") else {
                throw InvalidDestination(
                    "The user name may contain only letters, digits, dots, hyphens and "
                        + "underscores, and may not start with a hyphen.")
            }
            try Self.check(host: host, port: port)
            guard !path.isEmpty else {
                throw InvalidDestination("Enter a folder on the server.")
            }
            guard !path.hasPrefix("~") else {
                throw InvalidDestination(
                    "The folder may not start with ~. Leave out ~/ to use your home folder there.")
            }
            self.user = user
            self.host = host
            self.port = port
            self.path = try (Check.isAbsolute(path) ? "/" : "") + Check.path(path)
            self.hostKey = hostKey
        }

        /// Reads and checks it.
        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(
                user: values.decode(String.self, forKey: .user),
                host: values.decode(String.self, forKey: .host),
                port: values.decode(Int.self, forKey: .port),
                path: values.decode(String.self, forKey: .path),
                hostKey: values.decode(SSHHostKey.self, forKey: .hostKey))
        }

        /// Checks the address alone, which is needed before the host key is known.
        public static func check(host: String, port: Int) throws {
            try Check.host(host)
            try Check.port(port)
        }

        /// The repository as restic writes it.
        public var repository: String {
            // One slash ends the address. An absolute path brings a second one of its own.
            "sftp://\(user)@\(Check.bracketed(host)):\(port)/\(Check.percentEncoded(path))"
        }

        /// The name of the private key file.
        public static let keyFile = "id_backfetch"
        /// The name of the file that holds ``knownHosts``.
        public static let knownHostsFile = "known_hosts"
        private static let hostAlias = "backfetch"

        /// Our settings for ssh. As arguments and not in a file, because another program could change
        /// a file while a backup runs and so make ssh start any command. With `-F none`, ssh reads no
        /// settings from files.
        public static let sshArguments =
            ["-F", "none"]
            + [
                "IdentityFile=\(keyFile)",
                "IdentitiesOnly=yes",
                "IdentityAgent=none",
                "PreferredAuthentications=publickey",
                "BatchMode=yes",
                "UserKnownHostsFile=\(knownHostsFile)",
                "GlobalKnownHostsFile=/dev/null",
                "HostKeyAlias=\(hostAlias)",
                "StrictHostKeyChecking=yes",
                "UpdateHostKeys=no",
                "ConnectTimeout=15",
                "ServerAliveInterval=30",
                "LogLevel=INFO",
            ].flatMap { ["-o", $0] }

        /// The text of our known_hosts file: exactly the confirmed key.
        public var knownHosts: String { "\(Self.hostAlias) \(hostKey.rawValue)\n" }
    }

    /// A bucket in S3-compatible storage. The access keys are kept elsewhere.
    public struct S3: Codable, Equatable, Sendable {
        /// The address of the service, for example `https://s3.example.com`.
        public let endpoint: String
        /// The bucket.
        public let bucket: String
        /// A folder inside the bucket, or nil for the whole bucket.
        public let prefix: String?
        /// The region the provider names.
        public let region: String

        /// Checks and creates it.
        public init(endpoint: String, bucket: String, prefix: String?, region: String) throws {
            guard Check.name(bucket, extra: ".-_"), bucket != ".", bucket != ".." else {
                throw InvalidDestination(
                    "Enter the bucket name. It may contain only letters, digits, dots, hyphens "
                        + "and underscores.")
            }
            guard Check.name(region, extra: "-_") else {
                throw InvalidDestination(
                    "Enter the region, for example eu-central-1. Your storage provider names it.")
            }
            self.endpoint = try Self.checked(endpoint: endpoint)
            self.bucket = bucket
            let prefix = try Check.path(prefix ?? "")
            self.prefix = prefix.isEmpty ? nil : prefix
            self.region = region
        }

        /// Reads and checks it.
        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(
                endpoint: values.decode(String.self, forKey: .endpoint),
                bucket: values.decode(String.self, forKey: .bucket),
                prefix: values.decodeIfPresent(String.self, forKey: .prefix),
                region: values.decode(String.self, forKey: .region))
        }

        /// The repository as restic writes it.
        public var repository: String {
            let folder = prefix.map { "/" + Check.percentEncoded($0) } ?? ""
            return "s3:\(endpoint)/\(bucket)\(folder)"
        }

        /// Builds the address again from its checked parts, so that restic cannot read it
        /// differently than we do.
        private static func checked(endpoint: String) throws -> String {
            guard let url = URLComponents(string: endpoint, encodingInvalidCharacters: false),
                let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
                let urlHost = url.percentEncodedHost
            else {
                throw InvalidDestination(
                    "Enter the full address of the storage service, starting with https://.")
            }
            guard url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
                ["", "/"].contains(url.percentEncodedPath)
            else {
                throw InvalidDestination(
                    "The address may contain only the server, without user name, bucket or folder.")
            }
            let host = urlHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
            try Check.host(host)
            // A port with too many digits is there, but has no value.
            if url.rangeOfPort != nil { try Check.port(url.port ?? 0) }
            guard scheme == "https" || ["localhost", "127.0.0.1"].contains(host) else {
                throw InvalidDestination(
                    "The address must start with https://, so that nobody can listen in.")
            }
            let port = url.port.map { ":\($0)" } ?? ""
            return "\(scheme)://\(Check.bracketed(host))\(port)"
        }
    }
}

/// The checks that several kinds of destination share.
private enum Check {
    /// Whether `text` has only ASCII letters, digits and `extra`, and could not be taken for an
    /// option.
    static func name(_ text: String, extra: String) -> Bool {
        !text.isEmpty && !text.hasPrefix("-")
            && text.unicodeScalars.allSatisfy {
                isLetterOrDigit($0) || extra.unicodeScalars.contains($0)
            }
    }

    static func host(_ host: String) throws {
        guard name(host, extra: ".:-") else {
            throw InvalidDestination(
                "The server name may contain only letters, digits, dots, colons and hyphens, and "
                    + "may not start with a hyphen.")
        }
        let colons = host.filter { $0 == ":" }.count
        let looksLikeIPv6 = colons >= 2 && host.allSatisfy { $0.isHexDigit || ".:".contains($0) }
        guard colons == 0 || looksLikeIPv6 else {
            throw InvalidDestination("Enter the server name without the port.")
        }
    }

    static func port(_ port: Int) throws {
        guard (1...65535).contains(port) else {
            throw InvalidDestination("The port must be a number from 1 to 65535.")
        }
    }

    // Both look at scalars: a combining mark after a slash would otherwise hide the slash.
    static func isAbsolute(_ path: String) -> Bool { path.unicodeScalars.first == "/" }

    /// The path without slashes at either end or doubled ones.
    static func path(_ path: String) throws -> String {
        guard !path.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
        else {
            throw InvalidDestination(
                "The folder name contains a line break or another invisible character.")
        }
        let parts = path.unicodeScalars.split(separator: "/").map(String.init)
        guard !parts.contains("."), !parts.contains("..") else {
            throw InvalidDestination("The folder may not contain the parts \".\" or \"..\".")
        }
        return parts.joined(separator: "/")
    }

    static func bracketed(_ host: String) -> String { host.contains(":") ? "[\(host)]" : host }

    static func percentEncoded(_ path: String) -> String {
        path.utf8.map { byte in
            let scalar = Unicode.Scalar(byte)
            return isLetterOrDigit(scalar) || "/-._~".unicodeScalars.contains(scalar)
                ? String(scalar) : String(format: "%%%02X", byte)
        }.joined()
    }

    private static func isLetterOrDigit(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "a"..."z", "A"..."Z", "0"..."9": true
        default: false
        }
    }
}
