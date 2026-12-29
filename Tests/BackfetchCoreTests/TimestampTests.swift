import Foundation
import Testing

@testable import BackfetchCore

struct TimestampTests {
    @Test(
        arguments: [
            ("2027-01-15T08:00:00Z", 1_800_000_000, 0),
            ("2027-01-15T09:00:00.5+01:00", 1_800_000_000, 500_000_000),
            ("2027-01-15T02:30:00.123456789-05:30", 1_800_000_000, 123_456_789),
            ("1959-12-31T23:59:59.000000001Z", -315_619_201, 1),
        ] as [(String, Int, Int)])
    func readsTheTimesOfRestic(text: String, seconds: Int, nanoseconds: Int) {
        #expect(
            Timestamp(rfc3339: text) == Timestamp(seconds: seconds, nanoseconds: nanoseconds))
    }

    @Test(arguments: [
        "", "yesterday", "2027-01-15", "2027-01-15T08:00:00", "2027-13-15T08:00:00Z",
        "2027-01-15T08:00:00.Z", "2027-01-15T08:00:00.1234567891Z", "2027-01-15T08:00:00Z ",
    ])
    func refusesEverythingElse(text: String) {
        #expect(Timestamp(rfc3339: text) == nil)
    }

    /// The time of the parent decides which files are read again, so it is rounded as little as possible.
    @Test func aDateIsTheNearestPossibleOne() {
        for number in 0..<1000 {
            let time = Timestamp(seconds: 1_798_411_783 + number, nanoseconds: number * 999_983)
            let second = Timestamp(seconds: time.seconds, nanoseconds: 0).date
            let fraction = time.date.timeIntervalSince(second) * 1_000_000_000
            // `Date` has steps of 119 nanoseconds here.
            #expect(abs(fraction - Double(time.nanoseconds)) < 61)
        }
    }
}
