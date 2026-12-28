import Foundation
import Testing

@testable import BackfetchCore

struct ScheduleTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test(arguments: [(10, false), (58, true), (-90, true)] as [(Double, Bool)])
    func aBackupIsDueEveryHour(minutes: Double, due: Bool) {
        let last = now.addingTimeInterval(-minutes * 60)
        #expect(Schedule.isDue(now: now, status: status(last, .complete(vanished: []))) == due)
    }

    @Test func theFirstBackupIsAlwaysDue() {
        #expect(Schedule.isDue(now: now, status: nil))
        #expect(Schedule.isDue(now: now, status: Status()))
        #expect(Schedule.isDue(now: now, status: status(now, .failed(reason: "no space"))))
    }

    /// Connecting the disk starts the job. It must not end again without a backup.
    @Test(
        arguments: [
            (.waitingForDisk, true), (.failed(reason: "The backup disk was disconnected."), true),
            (.failed(reason: Status.stoppedBackup), false), (.incomplete(missed: []), false),
        ] as [(Status.Outcome, Bool)])
    func anAttemptWithoutABackupIsMadeUpForAtOnce(outcome: Status.Outcome, due: Bool) {
        var status = status(now - 20 * 60, .complete(vanished: []))
        status.record(.init(start: now - 10 * 60, end: now, outcome: outcome))
        #expect(Schedule.isDue(now: now, status: status) == due)
        status.record(.init(start: now - 5 * 60, end: now, outcome: .complete(vanished: [])))
        #expect(!Schedule.isDue(now: now, status: status))
    }

    private func status(_ start: Date, _ outcome: Status.Outcome) -> Status {
        var status = Status()
        status.record(.init(start: start, end: start, outcome: outcome))
        return status
    }
}
