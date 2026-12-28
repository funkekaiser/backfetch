/// The password of the repository. Whoever loses it loses the backup, so it is made to be written
/// down and typed in again.
///
/// Deliberately not `Codable`, and it prints as a placeholder, to keep it out of files and logs.
public struct RecoveryKey: Equatable, Sendable, CustomStringConvertible {
    /// The key as shown to the user, for example `abcd-efgh-…`. Exactly this text, including the
    /// dashes, is the restic password.
    public let text: String

    /// Without i, l, o, 0 and 1, which are easy to mix up.
    static let alphabet = Array("abcdefghjkmnpqrstuvwxyz23456789")
    private static let length = 32
    private static let groupLength = 4

    /// Makes a new random key, worth about 158 bits.
    public static func random() -> RecoveryKey {
        // On Apple systems this is the secure random source of the system (arc4random).
        var generator = SystemRandomNumberGenerator()
        return RecoveryKey(using: &generator)
    }

    /// For tests with a predictable generator.
    init(using generator: inout some RandomNumberGenerator) {
        // `Int.random` favours no value, unlike the remainder of a random number.
        self.init(
            characters: (0..<Self.length).map { _ in
                Self.alphabet[Int.random(in: 0..<Self.alphabet.count, using: &generator)]
            })
    }

    /// Reads a key that was typed or pasted. Upper case, spaces, line breaks and the position and
    /// kind of dashes do not matter. Wrong characters are reported, never guessed.
    public init(typed input: String) throws(TypingError) {
        let characters = input.unicodeScalars
            .filter { !Self.isSeparator($0) }
            .reduce(into: "") { $0.unicodeScalars.append($1) }
            .lowercased()
        if let wrong = characters.first(where: { !Self.alphabet.contains($0) }) {
            throw .unusedCharacter(wrong)
        }
        guard characters.count == Self.length else { throw .wrongLength(characters.count) }
        self.init(characters: Array(characters))
    }

    private init(characters: [Character]) {
        text = stride(from: 0, to: characters.count, by: Self.groupLength)
            .map { String(characters[$0..<($0 + Self.groupLength)]) }
            .joined(separator: "-")
    }

    private static func isSeparator(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isWhitespace { return true }
        switch scalar.properties.generalCategory {
        // `format` covers invisible characters that come along when copying.
        case .dashPunctuation, .format: return true
        default: return scalar == "\u{2212}"  // minus sign
        }
    }

    /// Why typed text is not a recovery key.
    public enum TypingError: Error, Equatable, CustomStringConvertible {
        /// A character that no key contains.
        case unusedCharacter(Character)
        /// Too few or too many characters, not counting dashes and spaces.
        case wrongLength(Int)

        /// For the user.
        public var description: String {
            switch self {
            case .unusedCharacter(let character):
                """
                A recovery key never contains "\(character)". It uses the letters a to z without \
                i, l and o, and the digits 2 to 9.
                """
            case .wrongLength(let count):
                "A recovery key has \(RecoveryKey.length) letters and digits, but this has \(count)."
            }
        }
    }

    /// A placeholder, so that the key cannot end up in a log by accident. Use ``text``.
    public var description: String { "(recovery key)" }
}
