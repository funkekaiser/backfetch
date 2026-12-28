import BackfetchCore
import Foundation

/// A notification.
struct Notice: Equatable {
    var title: String
    var text: String
}

/// Decides when to notify: at once about a new problem, then once a day until it is solved. Never about a
/// backup that went well.
struct NoticeSchedule {
    private static let day: TimeInterval = 24 * 60 * 60

    /// A reason to notify. Two failures are the same problem if they only differ in numbers.
    private enum Problem: Hashable {
        case unreadable
        case noBackupYet
        case failed(String)
        case incomplete
        case missed(String)
        case damaged
        case cannotTidyUp
        case tooOld
    }

    /// Everything that the user has been told about since things were last fine.
    private var told: Set<Problem> = []
    private var last: Date?

    /// The notification that is due now, if any. Counts as shown.
    mutating func notice(for state: AppModel.State, now: Date) -> Notice? {
        guard let problems = Self.problems(in: state) else { return nil }
        let all = problems.union(tooOld(state, now: now))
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
            return isNew ? Self.notice(for: state, now: now) : nil
        }
        // A last time in the future means that the clock was wrong.
        guard isNew || now < last || now.timeIntervalSince(last) >= Self.day else { return nil }
        self.last = now
        return Self.notice(for: state, now: now)
    }

    /// Nil if this says nothing about whether the problems are solved.
    private static func problems(in state: AppModel.State) -> Set<Problem>? {
        let status: Status
        switch state {
        case .loading: return nil
        case .unreadable: return [.unreadable]
        case .known(.notSetUp): return []
        case .known(.running(_, let before)):
            guard before.lastAttempt != nil else { return nil }
            status = before
        case .known(.idle(let current)): status = current
        }
        var problems: Set<Problem> = []
        switch status.lastAttempt?.outcome {
        case nil: problems.insert(.noBackupYet)
        case .failed(let reason): problems.insert(.failed(reason.filter { !$0.isNumber }))
        case .incomplete(let missed) where missed.isEmpty: problems.insert(.incomplete)
        case .incomplete(let missed): problems.formUnion(missed.map { .missed($0.path) })
        case .complete, .waitingForDisk: break
        }
        if status.damage != nil { problems.insert(.damaged) }
        if status.tidyUpProblem != nil { problems.insert(.cannotTidyUp) }
        return problems
    }

    private func tooOld(_ state: AppModel.State, now: Date) -> Set<Problem> {
        guard let status = state.status, status.lastAttempt != nil,
            status.isCompleteBackupTooOld(now: now)
        else { return [] }
        return [.tooOld]
    }

    private static func notice(for state: AppModel.State, now: Date) -> Notice {
        guard let status = state.status else {
            return Notice(title: "Backfetch needs your attention", text: state.words(now: now))
        }
        let title =
            if status.damage != nil {
                "Your stored backups are damaged"
            } else {
                switch status.lastAttempt?.outcome {
                case .failed: "Your backup failed"
                case .incomplete: "Your backup is incomplete"
                case .complete, .waitingForDisk, nil: "Backfetch needs your attention"
                }
            }
        return Notice(title: title, text: Situation.idle(status).words(now: now))
    }
}
