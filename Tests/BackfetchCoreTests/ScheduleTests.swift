import Foundation
import Testing

@testable import BackfetchCore

struct ScheduleTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test(
        arguments: [
            (10, false, false),
            (58, false, true),
            (58, true, false),
            (23 * 60, true, false),
            (24 * 60, true, true),
            (-30, false, true),
            (-30, true, true),
        ] as [(Double, Bool, Bool)])
    func dependsOnAgeAndPower(minutes: Double, battery: Bool, due: Bool) {
        let last = now.addingTimeInterval(-minutes * 60)
        #expect(Schedule.isDue(now: now, lastSnapshot: last, onBattery: battery) == due)
    }

    @Test(arguments: [true, false])
    func theFirstBackupIsAlwaysDue(battery: Bool) {
        #expect(Schedule.isDue(now: now, lastSnapshot: nil, onBattery: battery))
    }
}
