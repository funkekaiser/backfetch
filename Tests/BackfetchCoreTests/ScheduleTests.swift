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

    /// The longest time in a year without a turn for one of the destinations, in hours. Their jobs start at every full
    /// hour, and whoever comes first in line has the next turn.
    ///
    /// - Parameters:
    ///   - minutes: how long a backup to each of them takes.
    ///   - failing: the one whose backups always fail. Its own gaps do not count.
    ///   - cut: after how many minutes the Mac loses power, again and again. Nothing is saved about a backup that runs.
    private func longestGap(minutes: [Int], failing: Int? = nil, cut: Int? = nil) -> Double {
        // Always the same ones, so that a failure can be repeated.
        let ids = minutes.indices.map {
            UUID(uuid: (UInt8($0), 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))
        }
        var all = minutes.map { _ in Status() }
        var asked = [Int?](repeating: nil, count: minutes.count)
        var last = minutes.map { _ in 0 }
        var (minute, gap) = (0, 0)
        func date(_ minute: Int) -> Date { now + Double(minute) * 60 }
        while minute < 365 * 24 * 60 {
            let waiting = asked.indices.filter { asked[$0] != nil }
            let next = waiting.min {
                PlaceInLine(id: ids[$0], status: all[$0], now: date(minute))
                    < PlaceInLine(id: ids[$1], status: all[$1], now: date(minute))
            }
            let done = minute + (next.map { minutes[$0] } ?? 1)
            let nextCut = cut.map { (minute / $0 + 1) * $0 } ?? .max
            let end = min(done, nextCut)
            for hour in minute..<end where hour % 60 == 0 {
                for index in all.indices where index != next && asked[index] == nil {
                    if Schedule.isDue(now: date(hour), status: all[index]) { asked[index] = hour }
                }
            }
            if let next {
                all[next].beginTurn(at: date(minute))
                if done == end {
                    all[next].record(
                        .init(
                            asked: asked[next].map(date), start: date(minute), end: date(end),
                            outcome: next == failing
                                ? .failed(reason: "no") : .complete(vanished: [])))
                }
                asked[next] = nil
                if next != failing { gap = max(gap, minute - last[next]) }
                last[next] = minute
            }
            if end == nextCut { asked = asked.map { _ in nil } }
            minute = end
        }
        for index in all.indices where index != failing { gap = max(gap, minute - last[index]) }
        return Double(gap) / 60
    }

    /// Nobody is passed over for long, however long the backups to the others take.
    @Test(
        arguments: [
            ([2, 2, 2], 1.1), ([10, 10, 10], 1.5), ([20, 20, 20], 2), ([50, 50, 5], 3),
            ([70, 70, 5], 4.5), ([90, 90, 5], 4.5), ([170, 170, 5], 8), ([170, 170, 5, 5], 8),
            ([40, 40, 40, 40, 5], 4), ([70, 70, 70, 70, 5], 5),
        ] as [([Int], Double)])
    func everybodyGetsATurn(minutes: [Int], hours: Double) {
        let gap = longestGap(minutes: minutes)
        #expect(gap <= hours, "\(gap)")
        // One that always fails can make it longer, but not by much.
        for index in minutes.indices {
            let gap = longestGap(minutes: minutes, failing: index)
            #expect(gap <= hours, "\(gap)")
        }
    }

    /// Its first backup takes longer than the Mac ever stays on, and nobody may have to wait until it is done.
    @Test func oneThatIsCutOffAgainAndAgainDoesNotHoldUpTheOthers() {
        let gap = longestGap(minutes: [600, 5, 5], failing: 0, cut: 480)
        #expect(gap <= 8.5, "\(gap)")
    }

    /// A server that hangs would otherwise ask again as soon as it has given back the lock.
    @Test func theLongerWaitAfterFailuresCountsFromTheEnd() {
        var status = Status()
        var end = now
        for _ in 0..<3 {
            // It waited for three hours and then hung for one.
            status.record(
                .init(
                    asked: end, start: end + 3 * 3600, end: end + 4 * 3600,
                    outcome: .failed(reason: "Nothing moved.")))
            end += 4 * 3600
        }
        for hours in [0.1, 1, 2, 3.8] {
            #expect(!Schedule.isDue(now: end + hours * 3600, status: status), "\(hours)")
        }
        #expect(Schedule.isDue(now: end + 4 * 3600, status: status))
    }

    /// Or it could take its next turn before those that have waited for its end.
    @Test(
        arguments: [.complete(vanished: []), .incomplete(missed: []), .failed(reason: "no")]
            as [Status.Outcome])
    func afterALongBackupTheOthersGetTheirTurnFirst(outcome: Status.Outcome) {
        var status = Status()
        status.record(.init(asked: now, start: now, end: now + 50 * 3600, outcome: outcome))
        #expect(!Schedule.isDue(now: now + 50 * 3600, status: status))
        #expect(!Schedule.isDue(now: now + 50 * 3600 + 50 * 60, status: status))
        #expect(Schedule.isDue(now: now + 50 * 3600 + 56 * 60, status: status))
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
