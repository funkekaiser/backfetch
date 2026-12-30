import BackfetchCore
import Foundation

/// A notification.
struct Notice: Equatable {
    var title: String
    var text: String
    /// Whether it is only a reminder about the recovery sheets. It makes no sound and does not take the place of a
    /// problem.
    var isReminder = false
    /// Whether it is about a restore that has ended.
    var isAboutRestore = false
    /// The one destination it is about, or nil if it is about several or about Backfetch as a whole.
    var destination: UUID?

    /// Always the same one for the same subject, so that a new notification takes the place of the old one. One about
    /// another destination stays.
    var identifier: String {
        if isReminder { return "reminder" }
        if isAboutRestore { return "restore" }
        return ["problem", destination?.uuidString].compactMap { $0 }.joined(separator: "-")
    }
}

/// Decides when to notify: at once about a new kind of problem, then once a day about all of them together until they
/// are solved. Only once a week if nothing is wrong except that a location was not there for long. Never about a backup
/// that went well.
struct NoticeSchedule {
    private static let day: TimeInterval = 24 * 60 * 60

    /// The kinds. Which files are missed can change every hour, and that alone is no reason to notify again.
    enum Problem: Hashable {
        case damagedSettings
        case unreadable
        case noBackupYet
        case failed
        case incomplete
        case damaged
        case cannotTidyUp
        case tooOld
        case jobProblem
    }

    /// Something that can have problems: a destination, or Backfetch as a whole.
    struct Subject {
        /// Nil for Backfetch as a whole.
        fileprivate var id: UUID?
        /// What to call it. Nil if there is only one.
        fileprivate var name: String?
        /// Nil if this says nothing about whether the problems are solved.
        fileprivate var problems: Set<Problem>?
        fileprivate var title = "Backfetch needs your attention"
        fileprivate var text = ""

        /// A problem that concerns all destinations.
        init(_ problem: Problem, _ text: String) {
            problems = [problem]
            self.text = text
        }

        /// - Parameters:
        ///   - name: nil if there is only one.
        ///   - state: nil if what is wrong there is no news.
        ///   - jobProblem: why macOS may not start its backups.
        ///   - wasStoppedByUser: whether the user has stopped the last backup. Only the rest is news then.
        init(
            id: UUID, name: String? = nil, state: DestinationModel.State?,
            jobProblem: Explanation? = nil, wasStoppedByUser: Bool = false, now: Date
        ) {
            self.id = id
            self.name = name
            guard let state, var found = NoticeSchedule.problems(in: state, now: now) else {
                return
            }
            if wasStoppedByUser { found.remove(.failed) }
            let all = found.union(NoticeSchedule.tooOld(state, now: now))
                .union(jobProblem == nil ? [] : [.jobProblem])
            // Waiting does not solve what went wrong before. Forgotten, it would be news again after each wait.
            let isUnsolved = state.status?.hasProblemBeforeWait == true && !state.isTurnedOff
            problems = all.isEmpty && isUnsolved ? nil : all
            describe(state, jobProblem, wasStoppedByUser, now)
        }

        private mutating func describe(
            _ state: DestinationModel.State, _ jobProblem: Explanation?,
            _ wasStoppedByUser: Bool, _ now: Date
        ) {
            if state.isTurnedOff {
                text = jobProblem?.brief ?? ""
                return
            }
            guard let status = state.status else {
                text = state.words(now: now)
                return
            }
            switch status.decisiveOutcome {
            case .stopped where status.damage == nil:
                // Otherwise something else is the problem.
                if !wasStoppedByUser, jobProblem == nil { title = "Your backup was interrupted" }
            case .failed where status.damage == nil: title = "Your backup failed"
            case .incomplete where status.damage == nil: title = "Your backup is incomplete"
            default: title = status.problemTitle(now: now) ?? title
            }
            // How far a backup is changes all the time. That it only waits is a part of the problem.
            var state = state
            if case .known(.running(_, let before)) = state,
                case .known(let situation) = state, !situation.isWaiting
            {
                state = .known(.idle(before))
            }
            text = state.words(now: now, after: jobProblem)
        }
    }

    /// What the user has been told about one subject since it was last fine.
    private struct Told {
        var problems: Set<Problem> = []
        var last: Date
    }
    private var told: [UUID?: Told] = [:]

    /// The notification that is due now, if any. Counts as shown.
    ///
    /// - Parameter subjects: all that there are, the most important first. The others are forgotten.
    mutating func notice(for subjects: [Subject], now: Date) -> Notice? {
        let ids = subjects.map(\.id)
        told = told.filter { ids.contains($0.key) }
        var open: [Subject] = []
        var new: [Subject] = []
        var isReminderDue = false
        for subject in subjects {
            guard let problems = subject.problems else { continue }
            if problems.isEmpty {
                told[subject.id] = nil
                continue
            }
            var before = told[subject.id] ?? Told(last: now)
            // Directly after setup there is no backup yet, which is only a problem if it stays like that.
            let isNew = !problems.subtracting([.noBackupYet]).isSubset(of: before.problems)
            before.problems.formUnion(problems)
            told[subject.id] = before
            open.append(subject)
            if isNew {
                new.append(subject)
            } else if now < before.last
                || now.timeIntervalSince(before.last) >= (problems == [.tooOld] ? 7 : 1) * Self.day
            {
                // A last time in the future means that the clock was wrong.
                isReminderDue = true
            }
        }
        let named = isReminderDue ? open : new
        for subject in named { told[subject.id]?.last = now }
        return Self.notice(about: named)
    }

    private static func notice(about subjects: [Subject]) -> Notice? {
        guard let first = subjects.first else { return nil }
        if subjects.count == 1 {
            // The title says that already, and macOS cuts off the end.
            let text = first.text.trimmingPrefix(
                #/(Old backups are not being removed|The last backup failed \([^)]*\)): /#)
            return Notice(
                title: first.title, text: first.name.map { "\($0): \(text)" } ?? String(text),
                destination: first.id)
        }
        let names = subjects.compactMap(\.name)
        // With one destination, it is that and Backfetch as a whole.
        if names.isEmpty {
            let texts = subjects.map(\.text).joined(separator: " ")
            return Notice(title: first.title, text: texts)
        }
        // More would not fit into one.
        let list = "\(quoted(names)): the Backfetch menu says what is wrong."
        if first.id == nil { return Notice(title: first.title, text: "\(first.text) \(list)") }
        return Notice(title: "\(names.count) backup locations need your attention", text: list)
    }

    /// Nil if this says nothing about whether the problems are solved.
    private static func problems(
        in state: DestinationModel.State, now: Date
    ) -> Set<Problem>? {
        let status: Status
        switch state {
        case .loading, .known(.stopped): return nil
        case .unreadable, .unknown: return [.unreadable]
        // By choice, so nothing is wrong, except if turning off did not work.
        case .known(.notSetUp), .known(.turnedOff): return []
        case .known(.running(_, let before)):
            guard before.lastAttempt != nil else {
                return state.needsAttention(now: now) ? [.tooOld] : nil
            }
            status = before
        case .known(.idle(let current)): status = current
        }
        var problems: Set<Problem> = []
        switch status.decisiveOutcome {
        case nil: problems.insert(.noBackupYet)
        case .failed, .stopped: problems.insert(.failed)
        case .incomplete: problems.insert(.incomplete)
        case .complete, .waitingForDisk, .waitingForWiFi: break
        }
        if status.damage != nil { problems.insert(.damaged) }
        if status.isTidyUpFailing { problems.insert(.cannotTidyUp) }
        return problems
    }

    private static func tooOld(_ state: DestinationModel.State, now: Date) -> Set<Problem> {
        if state.isTurnedOff { return [] }
        guard let status = state.status, status.lastAttempt != nil,
            status.isCompleteBackupTooOld(now: now)
        else { return [] }
        return [.tooOld]
    }
}

/// Names in one sentence: “A”, “B” and “C”.
func quoted(_ names: [String]) -> String {
    let names = names.map { "“\($0)”" }
    guard let last = names.last, names.count > 1 else { return names.first ?? "" }
    return "\(names.dropLast().joined(separator: ", ")) and \(last)"
}
