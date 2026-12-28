import Foundation
import Testing

@testable import BackfetchCore

/// The parent was made between 1000 and 2000, and now it is 5000.
struct UnnoticedChangeTests {
    private func isPossible(
        modified: Int, changed: Int, nanoseconds: Int = 0, start: Double = 1000, end: Double? = 2000
    ) -> Bool {
        UnnoticedChange(
            parentStart: Date(timeIntervalSince1970: start),
            parentEnd: end.map(Date.init(timeIntervalSince1970:)),
            now: Date(timeIntervalSince1970: 5000)
        ).isPossible(
            modified: .init(seconds: modified, nanoseconds: nanoseconds),
            changed: .init(seconds: changed, nanoseconds: nanoseconds))
    }

    @Test func anOldTimeWithANewCtimeIsSuspicious() {
        #expect(isPossible(modified: 10, changed: 3000))
        #expect(isPossible(modified: 10, changed: 1000))
        #expect(!isPossible(modified: 10, changed: 999, nanoseconds: 999_999_999))
    }

    /// restic sees by itself that the time is another one.
    @Test func anOrdinaryChangeIsNot() {
        #expect(!isPossible(modified: 3000, changed: 3000))
        // Unless we do not know when the parent ended.
        #expect(isPossible(modified: 3000, changed: 3000, end: nil))
    }

    /// restic could have read the file with this time, before the change that set it back.
    @Test func aTimeFromDuringTheParentProvesNothing() {
        #expect(isPossible(modified: 1500, changed: 3000))
        #expect(isPossible(modified: 2000, changed: 3000, nanoseconds: 900_000_000))
    }

    /// The time is newer than the parent, but the parent could already have had it.
    @Test func aTimeThatWasInTheFutureProvesNothing() {
        #expect(isPossible(modified: 3000, changed: 2500))
        #expect(isPossible(modified: 3000, changed: 3500))
        #expect(isPossible(modified: 9000, changed: 3000))
    }

    @Test func wrongClocks() {
        #expect(isPossible(modified: 10, changed: 9000))
        // The parent was made in the future, so nothing can be compared with it.
        #expect(isPossible(modified: 10, changed: 10, start: 9000, end: 9100))
    }

    @Test func aFractionOfASecondIsRoundedToTheSafeSide() {
        #expect(isPossible(modified: 10, changed: 1000, start: 1000.9))
    }

    @Test func readsTheCtimeFromAListing() throws {
        let file = try #require(
            SnapshotFile(
                line: #"{"type":"file","path":"/a","size":1,"mtime":"1970-01-01T00:00:01Z","#
                    + #""ctime":"1970-01-01T01:00:02.5+01:00","inode":7}"#))
        #expect(file.modified == .init(seconds: 1, nanoseconds: 0))
        #expect(file.changed == .init(seconds: 2, nanoseconds: 500_000_000))
    }
}
