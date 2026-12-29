import Foundation

extension Destination {
    /// A folder in a shared folder (SMB), for example on a NAS. The password is kept elsewhere.
    public struct Share: Codable, Equatable, Sendable {
        /// Host name or IP address.
        public let host: String
        /// Nil for the usual one.
        public let port: Int?
        /// What the server calls the shared folder.
        public let share: String
        /// The folder in it. Never the top, which can be very large, or closed to this user.
        public let folder: String
        /// The login name.
        public let user: String

        /// Checks and creates it.
        public init(host: String, port: Int? = nil, share: String, folder: String, user: String)
            throws
        {
            try Check.host(host)
            if let port { try Check.port(port) }
            guard !share.isEmpty, share != ".", share != "..",
                !share.unicodeScalars.contains("/"), !Check.hasControlCharacter(share)
            else {
                throw InvalidDestination(
                    "Enter the name of the shared folder, without a slash. The folder in it has a field of its own."
                )
            }
            guard !user.isEmpty, !Check.hasControlCharacter(user) else {
                throw InvalidDestination("Enter the user name for the server.")
            }
            self.host = host
            self.port = port
            self.share = share
            self.folder = try Self.checked(folder: folder)
            self.user = user
        }

        /// Reads and checks it.
        public init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(
                host: values.decode(String.self, forKey: .host),
                port: values.decodeIfPresent(Int.self, forKey: .port),
                share: values.decode(String.self, forKey: .share),
                folder: values.decode(String.self, forKey: .folder),
                user: values.decode(String.self, forKey: .user))
        }

        private static func checked(folder: String) throws -> String {
            let path = try Check.path(folder)
            guard !path.isEmpty else {
                throw InvalidDestination("Enter a folder in the shared folder.")
            }
            let isShownEverywhere = path.unicodeScalars.split(separator: "/").allSatisfy { name in
                !name.contains { ":*?\"<>|\\".unicodeScalars.contains($0) }
                    && name.last != "." && name.last != " "
            }
            guard isShownEverywhere else {
                throw InvalidDestination(
                    "The name of the folder may not contain : * ? \" < > | or \\, and may not end with a dot or a "
                        + "space. Some servers cannot show such names.")
            }
            return path
        }

        /// The address of the shared folder for macOS, without the user.
        public var address: String {
            "smb://\(Check.bracketed(host))\(port.map { ":\($0)" } ?? "")/\(Check.percentEncoded(share))"
        }

        /// Whether `device` is this shared folder. macOS lists it as "//user@server/share", percent-encoded, and in
        /// either Unicode spelling.
        public func isConnected(as device: String) -> Bool {
            guard device.hasPrefix("//") else { return false }
            let parts = device.dropFirst(2).split(
                separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, let server = parts[0].split(separator: "@").last,
                let share = parts[1].removingPercentEncoding
            else { return false }
            let ports: [Int?] = port == nil || port == 445 ? [nil, 445] : [port]
            let isServer = ports.contains { port in
                let expected = Check.bracketed(host) + (port.map { ":\($0)" } ?? "")
                return server.lowercased() == expected.lowercased()
            }
            // Two Swift strings are equal if only their Unicode spelling differs.
            return isServer && share.lowercased() == self.share.lowercased()
        }
    }
}
