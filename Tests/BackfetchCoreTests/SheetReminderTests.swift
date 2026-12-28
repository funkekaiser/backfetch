import BackfetchCore
import Foundation
import Testing

struct SheetReminderTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    @Test func asksAfterAYear() {
        #expect(!SheetReminder(seen: now).isDue(now: now))
        #expect(!SheetReminder(seen: now - 364 * day).isDue(now: now))
        #expect(SheetReminder(seen: now - 365 * day).isDue(now: now))
        // Asked already, and not answered.
        #expect(SheetReminder(seen: nil).isDue(now: now))
    }

    @Test func aDateInTheFutureIsNoReason() {
        #expect(!SheetReminder(seen: now + 5000 * day).isDue(now: now))
    }

    @Test func theFileHasOneDateOrNone() throws {
        for reminder in [SheetReminder(seen: now), SheetReminder(seen: nil)] {
            let data = try JSONEncoder().encode(reminder)
            #expect(try JSONDecoder().decode(SheetReminder.self, from: data) == reminder)
        }
    }
}
