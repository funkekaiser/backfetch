/// The password of the repository. Whoever loses it loses the backup, so it is made to be written
/// down and typed in again.
///
/// Deliberately not `Codable`, and it prints as a placeholder, to keep it out of files and logs.
public struct RecoveryKey: Equatable, Sendable, CustomStringConvertible {
    /// The key as shown to the user, for example `abcde-fghjk-…`. Exactly this text, including the
    /// dashes, is the restic password.
    public let text: String

    /// Without i, l, o, 0 and 1, which are easy to mix up.
    static let alphabet = Array("abcdefghjkmnpqrstuvwxyz23456789")
    private static let length = 40
    /// How many characters are between two dashes.
    public static let groupLength = 5

    /// Makes a new random key, worth about 198 bits.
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
        let characters = Self.characters(of: input)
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

    private static func characters(of input: String) -> String {
        input.unicodeScalars
            .filter { !isSeparator($0) }
            .reduce(into: "") { $0.unicodeScalars.append($1) }
            .lowercased()
    }

    private static func isSeparator(_ scalar: Unicode.Scalar) -> Bool {
        if scalar.properties.isWhitespace { return true }
        switch scalar.properties.generalCategory {
        // `format` covers invisible characters that come along when copying.
        case .dashPunctuation, .format: return true
        default: return scalar == "\u{2212}"  // minus sign
        }
    }

    /// How many groups a key has. They are counted from 1.
    public static let groupCount = length / groupLength
    /// The parts between the dashes, in the order on the sheet.
    public var groups: [String] { text.split(separator: "-").map(String.init) }
    /// How many groups the user types in to show that the sheet is there.
    private static let groupsToConfirm = 3

    /// Chooses the groups to ask for, in the order on the sheet.
    public static func randomGroups() -> [Int] {
        (1...groupCount).shuffled().prefix(groupsToConfirm).sorted()
    }

    /// Throws ``WrongGroups`` unless these are three groups of this key.
    ///
    /// - Parameter typed: what was typed, by the number of the group. Read as leniently as a whole key.
    public func confirm(_ typed: [Int: String]) throws(WrongGroups) {
        let groups = groups
        let wrong = typed.keys.sorted().filter { number in
            !groups.indices.contains(number - 1)
                || Self.characters(of: typed[number] ?? "") != groups[number - 1]
        }
        guard wrong.isEmpty, typed.count == Self.groupsToConfirm else {
            throw WrongGroups(numbers: wrong)
        }
    }

    /// What was typed is not on the sheet with this key.
    public struct WrongGroups: Error, Equatable, CustomStringConvertible {
        /// The wrong groups, or empty if it was not the right number of groups.
        public var numbers: [Int]

        /// For the user.
        public var description: String {
            switch numbers.count {
            case 0: "Type in all three groups."
            case 1: "Group \(numbers[0]) is not the same as on the sheet. Please compare it."
            default:
                "Groups \(numbers.map(String.init).joined(separator: " and ")) are not the same as on the "
                    + "sheet. Please compare them."
            }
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
