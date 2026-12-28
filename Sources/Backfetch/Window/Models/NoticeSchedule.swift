import BackfetchCore
import Foundation

/// A notification.
struct Notice: Equatable {
    var title: String
    var text: String
    /// Whether it is only a reminder. It makes no sound and does not take the place of a problem.
    var isReminder = false
    /// Which place it is about.
    var place = Place.first

    /// Always the same one for the same kind, so that a new notification takes the place of the old one. One about
    /// the other place stays.
    var identifier: String {
        if isReminder { return "reminder" }
        return place == .first ? "problem" : "problem-second"
    }
}

/// Decides when to notify: at once about a new kind of problem, then once a day until it is solved. Never about
/// a backup that went well.
struct NoticeSchedule {
    private static let day: TimeInterval = 24 * 60 * 60

    /// The kinds. Which files are missed can change every hour, and that alone is no reason to notify again.
    private enum Problem: Hashable {
        case unreadable
        case noBackupYet
        case failed
        case incomplete
        case damaged
        case cannotTidyUp
        case tooOld
        case jobProblem
    }

    /// Everything that the user has been told about since things were last fine.
    private var told: Set<Problem> = []
    private var last: Date?

    /// The notification that is due now, if any. Counts as shown.
    ///
    /// - Parameter jobProblem: why macOS may not start the backups.
    mutating func notice(
        for state: AppModel.State, jobProblem: String? = nil, now: Date
    ) -> Notice? {
        guard let problems = Self.problems(in: state) else { return nil }
        let all = problems.union(tooOld(state, now: now))
            .union(jobProblem == nil ? [] : [.jobProblem])
        guard !all.isEmpty else {
            told = []
            last = nil
            return nil
        }
        // Directly after setup there is no backup yet, which is only a problem if it stays like that.
        let isNew = !all.subtracting([.noBackupYet]).isSubset(of: told)
        told.formUnion(all)
        guard let last else {
            self.last = now
            return isNew ? Self.notice(for: state, jobProblem: jobProblem, now: now) : nil
        }
        // A last time in the future means that the clock was wrong.
        guard isNew || now < last || now.timeIntervalSince(last) >= Self.day else { return nil }
        self.last = now
        return Self.notice(for: state, jobProblem: jobProblem, now: now)
    }

    /// Nil if this says nothing about whether the problems are solved.
    private static func problems(in state: AppModel.State) -> Set<Problem>? {
        let status: Status
        switch state {
        case .loading, .known(.stopped): return nil
        case .unreadable, .damagedSettings: return [.unreadable]
        // By choice, so nothing is wrong, except if turning off did not work.
        case .known(.notSetUp), .known(.turnedOff): return []
        case .known(.running(_, let before)):
            guard before.lastAttempt != nil else { return nil }
            status = before
        case .known(.idle(let current)): status = current
        }
        var problems: Set<Problem> = []
        switch status.lastAttempt?.outcome {
        case nil: problems.insert(.noBackupYet)
        case .failed: problems.insert(.failed)
        case .incomplete: problems.insert(.incomplete)
        case .complete, .waitingForDisk: break
        }
        if status.damage != nil { problems.insert(.damaged) }
        if status.isTidyUpFailing { problems.insert(.cannotTidyUp) }
        return problems
    }

    private func tooOld(_ state: AppModel.State, now: Date) -> Set<Problem> {
        if case .known(.turnedOff) = state { return [] }
        guard let status = state.status, status.lastAttempt != nil,
            status.isCompleteBackupTooOld(now: now)
        else { return [] }
        return [.tooOld]
    }

    private static func notice(
        for state: AppModel.State, jobProblem: String?, now: Date
    ) -> Notice {
        if case .known(.turnedOff) = state, let jobProblem {
            return Notice(title: "Backfetch needs your attention", text: jobProblem)
        }
        guard let status = state.status else {
            return Notice(title: "Backfetch needs your attention", text: state.words(now: now))
        }
        let title =
            switch status.lastAttempt?.outcome {
            case .failed where status.damage == nil: "Your backup failed"
            case .incomplete where status.damage == nil: "Your backup is incomplete"
            default: "Backfetch needs your attention"
            }
        let words = Situation.idle(status).words(now: now)
        return Notice(title: title, text: jobProblem.map { "\($0) \(words)" } ?? words)
    }
}
