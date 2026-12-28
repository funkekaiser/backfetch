import Foundation
import Testing

@testable import BackfetchCore

struct ScheduleTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test(arguments: [(10, false), (58, true), (-90, true)] as [(Double, Bool)])
    func aBackupIsDueEveryHour(minutes: Double, due: Bool) {
        let last = now.addingTimeInterval(-minutes * 60)
        #expect(Schedule.isDue(now: now, lastSnapshot: last) == due)
    }

    @Test func theFirstBackupIsAlwaysDue() {
        #expect(Schedule.isDue(now: now, lastSnapshot: nil))
    }
}
