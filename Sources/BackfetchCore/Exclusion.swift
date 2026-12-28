/// Something that is left out of the backup: an absolute path such as `/Users/example/Library/Caches`. A
/// component that is just `*` stands for exactly one component with any name. A `*` inside a longer name is an
/// ordinary character.
///
/// An excluded folder takes everything inside it along. Names are compared byte by byte, as restic
/// does. So a different case or a different Unicode form of the same letter does not match, and the
/// file is backed up.
public struct Exclusion: RawRepresentable, Codable, Equatable, Sendable {
    /// The path as written above.
    public let rawValue: String
    /// In UTF-8. Nil stands for `*`.
    private let components: [[UInt8]?]

    private static let slash = UInt8(ascii: "/")

    /// Creates an exclusion, or returns nil if the text could mean more than it says: when it is not an
    /// absolute path, has an empty, `.` or `..` component, or contains a null character.
    public init?(rawValue: String) {
        guard rawValue.utf8.first == Self.slash else { return nil }
        let parts = rawValue.utf8.dropFirst()
            .split(separator: Self.slash, omittingEmptySubsequences: false).map(Array.init)
        let refused: [[UInt8]] = [[], Array(".".utf8), Array("..".utf8)]
        guard parts.allSatisfy({ !refused.contains($0) && !$0.contains(0) }) else { return nil }
        self.rawValue = rawValue
        components = parts.map { $0 == [UInt8(ascii: "*")] ? nil : $0 }
    }

    /// Whether the item at this absolute path is left out, by itself or with a folder above it.
    ///
    /// Not for the source folders themselves: restic always backs up what it was told to, and
    /// applies exclusions only to what is inside.
    public func matches(_ path: String) -> Bool { matches(utf8: Array(path.utf8)) }

    /// The same for a path in UTF-8, which is faster for very many files.
    public func matches(utf8 path: [UInt8]) -> Bool {
        var position = 0
        for component in components {
            guard position < path.count, path[position] == Self.slash else { return false }
            position += 1
            let nameStart = position
            if let component {
                for byte in component {
                    guard position < path.count, path[position] == byte else { return false }
                    position += 1
                }
            } else {
                while position < path.count, path[position] != Self.slash { position += 1 }
                guard position > nameStart else { return false }
            }
            guard position == path.count || path[position] == Self.slash else { return false }
        }
        return true
    }

    /// The same rule as arguments for `restic backup`.
    public var resticArguments: [String] {
        let special = Set("\\*?[".utf8)
        let pattern = components.map { component in
            guard let component else { return "*" }
            let escaped = component.flatMap {
                special.contains($0) ? [UInt8(ascii: "\\"), $0] : [$0]
            }
            return String(decoding: escaped, as: UTF8.self)
        }
        return ["--exclude", "/" + pattern.joined(separator: "/")]
    }
}
