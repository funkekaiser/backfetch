/// Something that is left out of the backup. There are exactly two forms:
///
/// - An absolute path such as `/Users/example/Library/Caches`. A component that is just `*` stands
///   for exactly one component with any name. A `*` inside a longer name is an ordinary character.
/// - A plain name such as `node_modules`, which matches a file or folder of that name anywhere.
///   There are no wildcards in this form.
///
/// An excluded folder takes everything inside it along. Names are compared byte by byte, as restic
/// does. So a different case or a different Unicode form of the same letter does not match, and the
/// file is backed up.
public struct Exclusion: RawRepresentable, Codable, Equatable, Sendable {
    /// The path or name as written above.
    public let rawValue: String
    private let isPath: Bool
    /// In UTF-8. Nil stands for `*`.
    private let components: [[UInt8]?]

    private static let slash = UInt8(ascii: "/")

    /// Creates an exclusion, or returns nil if the text could mean more than it says: when it is
    /// empty, has an empty, `.` or `..` component, is a relative path, or contains a null character.
    public init?(rawValue: String) {
        isPath = rawValue.utf8.first == Self.slash
        let parts = rawValue.utf8.dropFirst(isPath ? 1 : 0)
            .split(separator: Self.slash, omittingEmptySubsequences: false).map(Array.init)
        let refused: [[UInt8]] = [[], Array(".".utf8), Array("..".utf8)]
        guard isPath || parts.count == 1,
            parts.allSatisfy({ !refused.contains($0) && !$0.contains(0) })
        else { return nil }
        self.rawValue = rawValue
        let isPath = isPath
        components = parts.map { isPath && $0 == [UInt8(ascii: "*")] ? nil : $0 }
    }

    /// Whether the item at this absolute path is left out, by itself or with a folder above it.
    ///
    /// Not for the source folders themselves: restic always backs up what it was told to, and
    /// applies exclusions only to what is inside.
    public func matches(_ path: String) -> Bool { matches(utf8: Array(path.utf8)) }

    /// The same for a path in UTF-8, which is faster for very many files.
    public func matches(utf8 path: [UInt8]) -> Bool {
        if isPath { return matchesComponents(of: path, from: 0) }
        return path.indices.contains {
            path[$0] == Self.slash && matchesComponents(of: path, from: $0)
        }
    }

    /// Compares our components with those of `path`, beginning at the slash at `start`.
    private func matchesComponents(of path: [UInt8], from start: Int) -> Bool {
        var position = start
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
        // A "!" at the start would turn restic's pattern into its opposite.
        let special = Set("\\*?[!".utf8)
        let pattern = components.map { component in
            guard let component else { return "*" }
            let escaped = component.flatMap {
                special.contains($0) ? [UInt8(ascii: "\\"), $0] : [$0]
            }
            return String(decoding: escaped, as: UTF8.self)
        }
        return ["--exclude", (isPath ? "/" : "") + pattern.joined(separator: "/")]
    }
}
