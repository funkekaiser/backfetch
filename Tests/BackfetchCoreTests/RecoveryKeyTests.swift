import Testing

@testable import BackfetchCore

/// SplitMix64: the same numbers on every run, so that the statistics below cannot fail by chance.
private struct PredictableGenerator: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

struct RecoveryKeyTests {
    private let example = "abcd-efgh-jkmn-pqrs-tuvw-xyz2-3456-789a"

    @Test func hasTheAgreedForm() {
        #expect(RecoveryKey.alphabet.count == 31)
        #expect(Set(RecoveryKey.alphabet).count == 31)
        #expect(Set(RecoveryKey.alphabet).isDisjoint(with: "ilo01"))
        for _ in 0..<100 {
            let groups = RecoveryKey.random().text.split(
                separator: "-", omittingEmptySubsequences: false)
            #expect(groups.map(\.count) == Array(repeating: 4, count: 8))
            #expect(groups.joined().allSatisfy(RecoveryKey.alphabet.contains))
        }
    }

    @Test func isDifferentEachTime() {
        #expect(Set((0..<1000).map { _ in RecoveryKey.random().text }).count == 1000)
    }

    /// The remainder of a random byte would make 8 of the 31 characters 12% more frequent.
    @Test func usesEachCharacterEquallyOften() {
        var generator = PredictableGenerator(state: 1)
        var counts: [Character: Int] = [:]
        for _ in 0..<10_000 {
            for character in RecoveryKey(using: &generator).text where character != "-" {
                counts[character, default: 0] += 1
            }
        }
        let expected = 320_000.0 / 31
        #expect(counts.count == 31)
        #expect(counts.values.allSatisfy { abs(Double($0) - expected) < expected * 0.05 })
    }

    @Test(arguments: [
        "abcd-efgh-jkmn-pqrs-tuvw-xyz2-3456-789a",
        "ABCD-EFGH-JKMN-PQRS-TUVW-XYZ2-3456-789A",
        "abcdefghjkmnpqrstuvwxyz23456789a",
        "  abcd efgh jkmn pqrs\ntuvw\txyz2 3456 789a \r\n",
        "ab-cdefgh--jkmn-pqrstuvw-xyz2-3456789-a-",
        "abcd\u{2013}efgh\u{2014}jkmn\u{2011}pqrs\u{2212}tuvw\u{00A0}xyz2\u{200B}3456\u{00AD}789a",
    ])
    func readsTypedKeys(input: String) throws {
        #expect(try RecoveryKey(typed: input).text == example)
    }

    @Test func readsBackWhatItMade() throws {
        let key = RecoveryKey.random()
        #expect(try RecoveryKey(typed: key.text) == key)
    }

    @Test(arguments: ["i", "L", "o", "0", "1", "ä", "_"] as [Character])
    func reportsCharactersThatNoKeyContains(wrong: Character) {
        let lowercase = Character(wrong.lowercased())
        #expect(throws: RecoveryKey.TypingError.unusedCharacter(lowercase)) {
            try RecoveryKey(typed: "\(wrong)" + example.dropFirst())
        }
    }

    @Test func reportsAWrongLength() {
        #expect(throws: RecoveryKey.TypingError.wrongLength(0)) { try RecoveryKey(typed: " - ") }
        #expect(throws: RecoveryKey.TypingError.wrongLength(31)) {
            try RecoveryKey(typed: String(example.dropLast()))
        }
        #expect(throws: RecoveryKey.TypingError.wrongLength(33)) {
            try RecoveryKey(typed: example + "a")
        }
    }

    @Test func doesNotPrintItself() throws {
        let key = try RecoveryKey(typed: example)
        let sheet = RecoverySheet(repository: "/a", region: nil, key: key)
        for text in ["\(key)", String(reflecting: key), "\(sheet)", "\([key])"] {
            #expect(!text.contains("abcd"))
        }
    }

    @Test func asksForThreeDifferentGroups() {
        for _ in 0..<100 {
            let groups = RecoveryKey.randomGroups()
            #expect(Set(groups).count == 3 && groups == groups.sorted())
            #expect(groups.allSatisfy((1...8).contains))
        }
    }

    @Test func confirmsGroupsOfThisKeyOnly() throws {
        let key = try RecoveryKey(typed: example)
        try key.confirm([1: "abcd", 3: " JK-mn ", 8: "789a"])
        for (typed, wrong) in [
            ([1: "abcd", 3: "jkmm", 8: "789"], [3, 8]),
            ([1: "efgh", 2: "abcd", 3: "jkmn"], [1, 2]),
            ([1: "abcd", 2: "", 3: "jkmn"], [2]), ([0: "abcd", 1: "abcd", 9: "789a"], [0, 9]),
            // Too few or too many.
            ([:], []), ([1: "abcd", 2: "efgh"], []),
            ([1: "abcd", 2: "efgh", 3: "jkmn", 4: "pqrs"], []),
        ] as [([Int: String], [Int])] {
            #expect(throws: RecoveryKey.WrongGroups(numbers: wrong)) { try key.confirm(typed) }
        }
    }
}
