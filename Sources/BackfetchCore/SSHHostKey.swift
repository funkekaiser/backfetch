import CryptoKit
import Foundation

/// The public key by which an SSH server is recognised, without the server's name:
/// `ssh-ed25519 AAAA…`.
public struct SSHHostKey: RawRepresentable, Codable, Equatable, Sendable {
    /// Key type and key, separated by one space.
    public let rawValue: String
    /// What the user compares, written like ssh does: `SHA256:…`.
    public let fingerprint: String

    /// Accepted key types, best first.
    private static let types = [
        "ssh-ed25519", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384", "ecdsa-sha2-nistp521",
        "ssh-rsa",
    ]

    /// Nil unless the text is exactly one key. A line break could smuggle in a second one.
    public init?(rawValue: String) {
        let fields = rawValue.split(separator: " ", omittingEmptySubsequences: false)
        guard fields.count == 2, Self.types.contains(String(fields[0])),
            let key = Data(base64Encoded: String(fields[1]))
        else { return nil }
        // The key repeats its type: four bytes of length, then the name.
        let type = Data(fields[0].utf8)
        let header = Data([0, 0, 0, UInt8(type.count)]) + type
        guard key.starts(with: header), key.count > header.count else { return nil }
        self.rawValue = rawValue
        let hash = Data(SHA256.hash(data: key)).base64EncodedString()
        fingerprint = "SHA256:" + hash.trimmingCharacters(in: CharacterSet(charactersIn: "="))
    }

    /// The best key in the output of `ssh-keyscan` for one server, or nil if there is none.
    public static func best(inScan output: String) -> SSHHostKey? {
        output.split(whereSeparator: \.isNewline)
            .compactMap { line in
                let fields = line.split(separator: " ")
                return fields.count == 3 ? SSHHostKey(rawValue: "\(fields[1]) \(fields[2])") : nil
            }
            .min { $0.rank < $1.rank }
    }

    private var rank: Int {
        Self.types.firstIndex { rawValue.hasPrefix($0 + " ") } ?? Self.types.count
    }
}
