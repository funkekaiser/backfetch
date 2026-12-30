import Testing

@testable import BackfetchCore

@Test func numbersAreWrittenTheEnglishWay() {
    #expect(1_234_567.inEnglish == "1,234,567")
    #expect(Int64(1_500_000_000).bytesInEnglish() == "1.5 GB")
    #expect(0.bytesInEnglish() == "Zero kB")
    #expect(0.bytesInEnglish(spellsOutZero: false) == "0 bytes")
}
