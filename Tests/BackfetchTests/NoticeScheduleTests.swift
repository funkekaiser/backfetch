import BackfetchCore
import Foundation
import Testing

@testable import Backfetch

@MainActor
struct NoticeScheduleTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let hour: TimeInterval = 3600
    private let id = UUID()

    /// The hours after the start at which there is a notification.
    private func hours(_ states: (Int) -> DestinationModel.State, count: Int = 60) -> [Int] {
        var schedule = NoticeSchedule()
        return (0..<count).filter {
            let now = start + Double($0) * hour
            let subject = NoticeSchedule.Subject(id: id, state: states($0), now: now)
            return schedule.notice(for: [subject], now: now) != nil
        }
    }

    private func status(_ outcome: Status.Outcome, at hoursAfter: Int) -> Status {
        let time = start + Double(hoursAfter) * hour
        return .after((time - hour, .complete(vanished: [])), (time - 60, outcome))
    }

    @Test func neverForNormalBackups() {
        #expect(hours { .known(.idle(status(.complete(vanished: ["/gone"]), at: $0))) }.isEmpty)
        #expect(hours { .known(.idle(status(.waitingForDisk, at: $0))) }.isEmpty)
        #expect(hours { .known(.idle(status(.waitingForWiFi, at: $0))) }.isEmpty)
        #expect(hours { _ in .known(.idle(.after((start, .waitingForWiFi)))) }.isEmpty)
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
                    let problem: Explanation? = isDamage ? nil : "It could not finish."
                    status.damage = isDamage ? "pack x" : nil
                    status.planTidyUp(
                        now: start + Double(hour / 24 * 24) * self.hour, problem: problem, inDays: 1
                    )
                }
                return .known(.idle(status))
            }, count: 100)
        #expect(found == [0, 24, 48])
    }

    /// macOS cuts long ones off, so the title says what is wrong, and the text begins with it.
    @Test func aNotificationSaysTheMostImportantFirst() throws {
        func notice(_ status: Status, _ jobProblem: Explanation? = nil) throws -> Notice {
            var schedule = NoticeSchedule()
            let subject = NoticeSchedule.Subject(
                id: UUID(), name: nil, state: .known(.idle(status)), jobProblem: jobProblem,
                now: start)
            let notice = schedule.notice(for: [subject], now: start)
            return try #require(notice)
        }
        let long = "It is full. Make room.\n\nOr wait."
        var full = status(.complete(vanished: []), at: 0)
        full.planTidyUp(now: start, problem: "\(long)", inDays: 1)
        let cleanUp = try notice(full)
        #expect(cleanUp.title == "Old backups are not being removed")
        #expect(cleanUp.text.hasPrefix("It is full. Make room. The last backup was complete"))
        let failed = status(.failed(reason: long), at: 0)
        #expect(try notice(failed).title == "Your backup failed")
        #expect(try notice(failed).text == "It is full. Make room.")
        let both = try notice(failed, Explanation("Nothing starts. Restart.\n\nOr so."))
        #expect(both.text == "Nothing starts. Restart. The last backup failed.")
    }

    @Test func neverAboutACleanUpThatWasStopped() {
        let found = hours { hour in
            var status = status(.complete(vanished: []), at: hour)
            status.recordStoppedTidyUp(now: start)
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

    /// A Mac that is often on a hotspot, or without its disk, for some hours. That solves nothing, so it is no news again.
    @Test(
        arguments: [.waitingForDisk, .waitingForWiFi] as [Status.Outcome],
        [.failed(reason: "Bad key."), .incomplete(missed: [.init(path: "/a", reason: "b")])]
            as [Status.Outcome])
    func aKnownProblemIsNoNewsAfterEachWait(wait: Status.Outcome, problem: Status.Outcome) {
        for isFirst in [true, false] {
            var status = Status()
            if !isFirst {
                status.record(
                    .init(start: start - 60, end: start, outcome: .complete(vanished: [])))
            }
            let found = hours(
                { hour in
                    let time = start + Double(hour) * self.hour - 60
                    let outcome = hour % 4 < 2 ? problem : wait
                    status.record(.init(start: time, end: time, outcome: outcome))
                    return .known(.idle(status))
                }, count: 144)
            #expect(found == [0, 24, 48, 72, 96, 120], "\(isFirst)")
        }
    }

    /// Whoever has to enter new access keys hears of it every day, also without any Wi-Fi.
    @Test func onAHotspotAProblemIsStillSaidEveryDay() {
        let status = Status.after(
            (start - 7200, .complete(vanished: [])), (start - 3600, .failed(reason: "Bad key.")),
            (start - 60, .waitingForWiFi))
        #expect(hours { _ in .known(.idle(status)) } == [0, 24, 48])
        var schedule = NoticeSchedule()
        let notice = schedule.notice(
            for: [.init(id: id, state: .known(.idle(status)), now: start)], now: start)
        #expect(notice?.title == "Your backup failed" && notice?.text.contains("Bad key.") == true)
    }

    @Test(arguments: [.waitingForDisk, .waitingForWiFi] as [Status.Outcome])
    func whenTheLastCompleteBackupIsTooOld(outcome: Status.Outcome) {
        let old = Status.after((start - 60, .complete(vanished: [])), (start, outcome))
        #expect(hours({ _ in .known(.idle(old)) }, count: 400) == [168, 336])
    }

    /// Only a location that is just away is reminded of so rarely.
    @Test func whatFailsIsStillSaidEveryDay() {
        let old = Status.after(
            (start - 60, .complete(vanished: [])), (start, .failed(reason: "Broken.")))
        let found = hours({ _ in .known(.idle(old)) }, count: 220)
        #expect(found == [0, 24, 48, 72, 96, 120, 144, 168, 192, 216])
    }

    @Test func aFirstBackupThatNeverStartsIsNoticedAfterADay() {
        #expect(hours { _ in .known(.idle(Status())) } == [24, 48])
    }

    @Test func aFirstBackupThatNeverGetsItsTurnIsNoticed() {
        let found = hours(
            { hour in
                let status = Status().shown(addedOn: start, now: start + Double(hour) * self.hour)
                return .known(.running(.init(phase: .waiting), status))
            }, count: 400)
        #expect(found == [169, 337])
    }

    /// With one destination there is no name to say.
    @Test(arguments: [true, false])
    func twoProblemsWithoutANameAreBothSaid(isAtOnce: Bool) {
        var schedule = NoticeSchedule()
        func notice(_ hour: Int, isBroken: Bool) -> Notice? {
            let now = start + Double(hour) * self.hour
            let state =
                isBroken ? failed(hour) : .known(.idle(status(.complete(vanished: []), at: hour)))
            return schedule.notice(
                for: [.init(.jobProblem, "No access."), .init(id: id, state: state, now: now)],
                now: now)
        }
        if !isAtOnce {
            #expect(notice(0, isBroken: false)?.text == "No access.")
            #expect(notice(1, isBroken: true)?.text.contains("Broken.") == true)
        }
        let text = notice(isAtOnce ? 0 : 24, isBroken: true)?.text ?? ""
        #expect(text.hasPrefix("No access. The last backup failed"), "\(text)")
        #expect(text.contains("Broken.") && !text.contains(" : "))
    }

    @Test func theTitleNamesTheProblem() {
        var schedule = NoticeSchedule()
        let notice = schedule.notice(
            for: [
                .init(
                    id: id, state: .known(.idle(status(.incomplete(missed: []), at: 0))),
                    now: start)
            ], now: start)
        #expect(notice?.title == "Your backup is incomplete")
        #expect(notice?.text.contains("something may be missing") == true)
    }

    /// Switching off the Mac is not a failure.
    @Test func aStoppedBackupIsCalledInterrupted() {
        var schedule = NoticeSchedule()
        let stopped = Status.Outcome.stopped
        let notice = schedule.notice(
            for: [
                .init(id: id, state: .known(.idle(status(stopped, at: 0))), now: start)
            ], now: start)
        #expect(notice?.title == "Your backup was interrupted")
    }

    // MARK: Several destinations

    private let names = ["A", "B", "C"]
    private let ids = [UUID(), UUID(), UUID()]

    /// The notifications of each hour. The states are those of three destinations.
    private func notices(
        _ states: (Int) -> [DestinationModel.State?], count: Int
    ) -> [Int: Notice] {
        var schedule = NoticeSchedule()
        var found: [Int: Notice] = [:]
        for index in 0..<count {
            let now = start + Double(index) * hour
            let subjects = zip(states(index), 0...).map { state, number in
                NoticeSchedule.Subject(
                    id: ids[number], name: names[number], state: state, now: now)
            }
            found[index] = schedule.notice(for: subjects, now: now)
        }
        return found
    }

    private func fine(_ hour: Int) -> DestinationModel.State {
        .known(.idle(status(.complete(vanished: []), at: hour)))
    }
    private func failed(_ hour: Int) -> DestinationModel.State {
        .known(.idle(status(.failed(reason: "Broken."), at: hour)))
    }

    /// Each new problem at once and with the name, and one reminder a day for all.
    @Test func thereIsOneDailyReminderForAll() {
        let found = notices(
            { [failed($0), $0 < 5 ? fine($0) : failed($0), $0 < 9 ? fine($0) : failed($0)] },
            count: 60)
        #expect(found.keys.sorted() == [0, 5, 9, 24, 48])
        #expect([0, 5, 9].map { found[$0]?.destination } == ids)
        #expect(
            [0, 5, 9].map { found[$0]?.text.prefix(3) } == ["A: ", "B: ", "C: "])
        for hour in [24, 48] {
            #expect(found[hour]?.destination == nil)
            #expect(found[hour]?.text.hasPrefix("“A”, “B” and “C”") == true)
        }
    }

    @Test func severalNewProblemsAtOnceAreOneNotification() {
        let found = notices({ [failed($0), fine($0), failed($0)] }, count: 3)
        #expect(found.keys.sorted() == [0])
        #expect(found[0]?.title == "2 backup locations need your attention")
        #expect(found[0]?.text.hasPrefix("“A” and “C”") == true)
    }

    /// That one is solved, or was stopped by the user, says nothing about the others.
    @Test func eachIsSolvedForItself() {
        let found = notices(
            { [$0 == 2 ? fine($0) : failed($0), $0 == 4 ? nil : failed($0), fine($0)] }, count: 26)
        #expect(found.keys.sorted() == [0, 3, 24])
        #expect(found[3]?.destination == ids[0])
        #expect(found[24]?.destination == nil)
    }

    @Test func oneThatWasRemovedIsForgotten() {
        let found = notices({ $0 < 5 ? [failed($0), failed($0)] : [fine($0)] }, count: 60)
        #expect(found.keys.sorted() == [0])
    }

    @Test func notificationsAboutDifferentDestinationsStayNextToEachOther() {
        let all = ids.map { Notice(title: "a", text: "b", destination: $0).identifier }
        #expect(Set(all + [Notice(title: "a", text: "b").identifier]).count == 4)
    }
}
