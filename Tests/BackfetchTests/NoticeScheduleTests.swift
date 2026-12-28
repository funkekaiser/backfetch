import BackfetchCore
import Foundation
import Testing

@testable import Backfetch

@MainActor
struct NoticeScheduleTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let hour: TimeInterval = 3600

    /// The hours after the start at which there is a notification.
    private func hours(_ states: (Int) -> AppModel.State, count: Int = 60) -> [Int] {
        var schedule = NoticeSchedule()
        return (0..<count).filter {
            schedule.notice(for: states($0), now: start + Double($0) * hour) != nil
        }
    }

    private func status(_ outcome: Status.Outcome, at hoursAfter: Int) -> Status {
        let time = start + Double(hoursAfter) * hour
        return .after((time - hour, .complete(vanished: [])), (time - 60, outcome))
    }

    @Test func neverForNormalBackups() {
        #expect(hours { .known(.idle(status(.complete(vanished: ["/gone"]), at: $0))) }.isEmpty)
        #expect(hours { .known(.idle(status(.waitingForDisk, at: $0))) }.isEmpty)
        #expect(hours { _ in .known(.notSetUp) }.isEmpty)
        #expect(hours { _ in .loading }.isEmpty)
        #expect(hours { _ in .known(.turnedOff(status(.failed(reason: "a"), at: -200))) }.isEmpty)
        // The first one can take days.
        #expect(hours { _ in .known(.running(nil, Status())) }.isEmpty)
    }

    @Test(
        arguments: [
            .failed(reason: "The disk is broken."), .incomplete(missed: []),
            .incomplete(missed: [.init(path: "/a", reason: "b")]),
        ] as [Status.Outcome])
    func atOnceAndThenOnceADay(outcome: Status.Outcome) {
        #expect(hours { .known(.idle(status(outcome, at: $0))) } == [0, 24, 48])
    }

    /// Backups go on well meanwhile. The checks at hours 24 and 48 do not help either, the one at hour 72 does.
    @Test(arguments: [true, false])
    func untilACheckIsClean(isDamage: Bool) {
        let found = hours(
            { hour in
                var status = status(
                    isDamage && hour < 72 ? .incomplete(missed: []) : .complete(vanished: []),
                    at: hour)
                if hour < 72 {
                    let problem = isDamage ? nil : "It could not finish."
                    status.damage = isDamage ? "pack x" : nil
                    status.planTidyUp(
                        now: start + Double(hour / 24 * 24) * self.hour, problem: problem, inDays: 1
                    )
                }
                return .known(.idle(status))
            }, count: 100)
        #expect(found == [0, 24, 48])
    }

    @Test func neverAboutACleanUpThatWasStopped() {
        let found = hours { hour in
            var status = status(.complete(vanished: []), at: hour)
            status.planTidyUp(now: start, problem: Status.stoppedTidyUp, inDays: 1)
            return .known(.idle(status))
        }
        #expect(found.isEmpty)
    }

    @Test func atOnceAboutAnotherKindOfProblem() {
        let files = [MissedItem(path: "/a", reason: ""), .init(path: "/b", reason: "")]
        // Another file from hour 5 on is the same kind of problem, a failure from hour 9 on is not.
        let found = hours(
            { hour in
                let outcome: Status.Outcome =
                    hour < 9
                    ? .incomplete(missed: Array(files.prefix(hour < 5 ? 1 : 2)))
                    : .failed(reason: "\(hour) GB are missing.")
                return .known(.idle(status(outcome, at: hour)))
            }, count: 40)
        #expect(found == [0, 9, 33])
    }

    @Test func atOnceAgainAfterItWasSolved() {
        let found = hours(
            { hour in
                .known(
                    .idle(
                        status(hour == 3 ? .complete(vanished: []) : .failed(reason: "x"), at: hour)
                    ))
            }, count: 10)
        #expect(found == [0, 4])
    }

    @Test func whenTheLastCompleteBackupIsTooOld() {
        let old = Status.after((start - 60, .complete(vanished: [])), (start, .waitingForDisk))
        #expect(hours({ _ in .known(.idle(old)) }, count: 100) == [72, 96])
    }

    @Test func aFirstBackupThatNeverStartsIsNoticedAfterADay() {
        #expect(hours { _ in .known(.idle(Status())) } == [24, 48])
    }

    @Test func theTitleNamesTheProblem() {
        var schedule = NoticeSchedule()
        let notice = schedule.notice(
            for: .known(.idle(status(.incomplete(missed: []), at: 0))), now: start)
        #expect(notice?.title == "Your backup is incomplete")
        #expect(notice?.text.contains("Something may be missing") == true)
    }
}
