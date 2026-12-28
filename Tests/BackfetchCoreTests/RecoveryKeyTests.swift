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
    private let example = "abcde-fghjk-mnpqr-stuvw-xyz23-45678-9abcd-efghj"

    @Test func hasTheAgreedForm() {
        #expect(RecoveryKey.alphabet.count == 31)
        #expect(Set(RecoveryKey.alphabet).count == 31)
        #expect(Set(RecoveryKey.alphabet).isDisjoint(with: "ilo01"))
        for _ in 0..<100 {
            let groups = RecoveryKey.random().text.split(
                separator: "-", omittingEmptySubsequences: false)
            #expect(groups.map(\.count) == Array(repeating: 5, count: 8))
            #expect(groups.joined().allSatisfy { RecoveryKey.alphabet.contains($0) })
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
        let expected = 400_000.0 / 31
        #expect(counts.count == 31)
        #expect(counts.values.allSatisfy { abs(Double($0) - expected) < expected * 0.05 })
    }

    @Test(arguments: [
        "abcde-fghjk-mnpqr-stuvw-xyz23-45678-9abcd-efghj",
        "ABCDE-FGHJK-MNPQR-STUVW-XYZ23-45678-9ABCD-EFGHJ",
        "abcdefghjkmnpqrstuvwxyz23456789abcdefghj",
        "  abcde fghjk mnpqr stuvw\nxyz23\t45678 9abcd efghj \r\n",
        "ab-cdefgh--jkmnp-qrstuvw-xyz2-3456789-abcdefgh-j-",
        "abcde\u{2013}fghjk\u{2014}mnpqr\u{2011}stuvw\u{2212}xyz23\u{00A0}45678\u{200B}9abcd\u{00AD}efghj",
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
        #expect(throws: RecoveryKey.TypingError.wrongLength(39)) {
            try RecoveryKey(typed: String(example.dropLast()))
        }
        #expect(throws: RecoveryKey.TypingError.wrongLength(41)) {
            try RecoveryKey(typed: example + "a")
        }
    }

    @Test func doesNotPrintItself() throws {
        let key = try RecoveryKey(typed: example)
        let sheet = RecoverySheet(folder: "/a", key: key)
        for text in ["\(key)", String(reflecting: key), "\(sheet)", "\([key])"] {
            #expect(!text.contains("abcd"))
        }
    }

    @Test func asksForThreeDifferentGroups() {
        for _ in 0..<100 {
            let groups = RecoveryKey.randomGroups()
            #expect(Set(groups).count == 3 && groups == groups.sorted())
            #expect(groups.allSatisfy { (1...8).contains($0) })
        }
    }

    @Test func confirmsGroupsOfThisKeyOnly() throws {
        let key = try RecoveryKey(typed: example)
        try key.confirm([1: "abcde", 3: " MN-pqr ", 8: "efghj"])
        for (typed, wrong) in [
            ([1: "abcde", 3: "mnpqq", 8: "efgh"], [3, 8]),
            ([1: "fghjk", 2: "abcde", 3: "mnpqr"], [1, 2]),
            ([1: "abcde", 2: "", 3: "mnpqr"], [2]),
            ([0: "abcde", 1: "abcde", 9: "efghj"], [0, 9]),
            // Too few or too many.
            ([:], []), ([1: "abcde", 2: "fghjk"], []),
            ([1: "abcde", 2: "fghjk", 3: "mnpqr", 4: "stuvw"], []),
        ] as [([Int: String], [Int])] {
            #expect(throws: RecoveryKey.WrongGroups(numbers: wrong)) { try key.confirm(typed) }
        }
    }
}
