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
        // Whoever has stopped the first one has none yet.
        #expect(
            Schedule.isDue(now: now, status: status(now, .failed(reason: Status.stoppedBackup))))
    }

    /// Connecting the disk starts the job. If it was missing, the job must not end again without a backup.
    @Test(
        arguments: [
            (.waitingForDisk, true), (.failed(reason: "The backup disk was disconnected."), false),
            (.failed(reason: Status.stoppedBackup), false), (.incomplete(missed: []), false),
        ] as [(Status.Outcome, Bool)])
    func anAttemptWithoutABackupIsMadeUpForAtOnce(outcome: Status.Outcome, due: Bool) {
        var status = status(now - 20 * 60, .complete(vanished: []))
        status.record(.init(start: now - 10 * 60, end: now, outcome: outcome))
        #expect(Schedule.isDue(now: now, status: status) == due)
        status.record(.init(start: now - 5 * 60, end: now, outcome: .complete(vanished: [])))
        #expect(!Schedule.isDue(now: now, status: status))
    }

    /// The hours at which the job makes a backup if it is started every hour.
    private func tries(
        hours: Range<Int>, _ status: inout Status, _ outcome: (Int) -> Status.Outcome
    ) -> [Int] {
        var tries: [Int] = []
        for hour in hours {
            // Never exactly on time.
            let time = now + Double(hour) * 3600 + Double(hour * 7 % 5)
            guard Schedule.isDue(now: time, status: status) else { continue }
            tries.append(hour)
            status.record(.init(start: time, end: time + 60, outcome: outcome(hour)))
        }
        return tries
    }

    @Test func afterEachFailureTheNextTryWaitsTwiceAsLongUpToFourHours() {
        var status = Status()
        #expect(tries(hours: 0..<16, &status) { .failed(reason: "\($0)") } == [0, 1, 3, 7, 11, 15])
    }

    @Test(arguments: [.complete(vanished: []), .incomplete(missed: [])] as [Status.Outcome])
    func aBackupThatEndsIsFollowedByTheNextInAnHour(outcome: Status.Outcome) {
        var status = Status()
        let hours = tries(hours: 0..<14, &status) { $0 == 7 ? outcome : .failed(reason: "no") }
        #expect(hours == [0, 1, 3, 7, 8, 9, 11])
    }

    /// With backups to several destinations that take longer than the start may be early. Each still gets one an hour.
    @Test(arguments: [2.0, 10, 18])
    func whoeverWaitsForOthersStillGetsABackupEveryHour(minutes: Double) {
        var all = [Status(), Status(), Status()]
        for hour in 0..<12 {
            let asked = now + Double(hour) * 3600 + Double(hour * 7 % 5)
            var free = asked
            // Always another order.
            for place in 0..<3 {
                let index = (place + hour * 2) % 3
                #expect(Schedule.isDue(now: asked, status: all[index]), "\(hour) \(index)")
                let start = free
                free = start + minutes * 60
                all[index].record(
                    .init(asked: asked, start: start, end: free, outcome: .complete(vanished: [])))
            }
        }
    }

    /// Or it could take its next turn before those that have waited for its end.
    @Test(
        arguments: [.complete(vanished: []), .incomplete(missed: []), .failed(reason: "no")]
            as [Status.Outcome])
    func afterALongBackupTheOthersGetTheirTurnFirst(outcome: Status.Outcome) {
        var status = Status()
        status.record(.init(asked: now, start: now, end: now + 50 * 3600, outcome: outcome))
        #expect(!Schedule.isDue(now: now + 50 * 3600, status: status))
        #expect(!Schedule.isDue(now: now + 50 * 3600 + 4 * 60, status: status))
        #expect(Schedule.isDue(now: now + 50 * 3600 + 6 * 60, status: status))
        // The clock was wrong.
        #expect(Schedule.isDue(now: now - 60, status: status))
    }

    /// Neither is a failure, and neither solves anything.
    @Test(arguments: [.waitingForDisk, .failed(reason: Status.stoppedBackup)] as [Status.Outcome])
    func waitingForTheDiskAndStoppingChangeNothing(outcome: Status.Outcome) {
        var status = Status()
        let hours = tries(hours: 0..<14, &status) {
            [3, 4].contains($0) ? outcome : .failed(reason: "no")
        }
        #expect(hours == [0, 1, 3, 4, 5, 9, 13])
    }

    /// The clock was wrong during the failure, or is wrong now.
    @Test(arguments: [-96_000, -3, -0.01, 4, 96_000] as [Double])
    func aWrongClockNeverMeansALongerWait(hours: Double) {
        var status = Status()
        for _ in 0..<9 { status.record(.init(start: now, end: now, outcome: .failed(reason: ""))) }
        #expect(!Schedule.isDue(now: now + 3.5 * 3600, status: status))
        #expect(Schedule.isDue(now: now + hours * 3600, status: status))
    }

    @Test func aStatusFromBeforeTheCountIsRead() throws {
        let old =
            #"{"lastAttempt": {"start": 0, "end": 1, "outcome": {"failed": {"reason": "x"}}}}"#
        let status = try JSONDecoder().decode(Status.self, from: Data(old.utf8))
        let start = Date(timeIntervalSinceReferenceDate: 0)
        #expect(!Schedule.isDue(now: start + 50 * 60, status: status))
        #expect(Schedule.isDue(now: start + 58 * 60, status: status))
    }

    private func status(_ start: Date, _ outcome: Status.Outcome) -> Status {
        var status = Status()
        status.record(.init(start: start, end: start, outcome: outcome))
        return status
    }
}
