import Foundation

/// What Backfetch remembers about its backups, for the schedule and for the user.
public struct Status: Codable, Equatable, Sendable {
    /// One try to make a backup.
    public struct Attempt: Codable, Equatable, Sendable {
        /// When it started.
        public var start: Date
        /// When it ended.
        public var end: Date
        /// What came of it.
        public var outcome: Outcome

        /// Creates an attempt.
        public init(start: Date, end: Date, outcome: Outcome) {
            self.start = start
            self.end = end
            self.outcome = outcome
        }
    }

    /// What came of an attempt: one of the three backup results, or no backup because the disk is
    /// not there. Snapshot IDs are not kept, because tagging a snapshot changes its ID.
    public enum Outcome: Codable, Equatable, Sendable {
        /// Everything is backed up, except files that were deleted or moved meanwhile.
        case complete(vanished: [String])
        /// There is a snapshot, but something is or may be missing from it.
        case incomplete(missed: [MissedItem])
        /// There is no usable snapshot.
        case failed(reason: String)
        /// The backup disk is not connected.
        case waitingForDisk

        /// Takes over the result of a backup that ran.
        ///
        /// - Parameter isDamaged: whether the repository is known to be damaged. Then no backup is
        ///   complete, because it may rely on data that is gone.
        public init(_ result: BackupResult, isDamaged: Bool) {
            switch result {
            case .complete where isDamaged: self = .incomplete(missed: [])
            case .complete(_, let vanished): self = .complete(vanished: vanished)
            case .incomplete(_, let missed): self = .incomplete(missed: missed)
            case .failed(let reason): self = .failed(reason: reason)
            }
        }
    }

    /// The last attempt, whatever came of it.
    public private(set) var lastAttempt: Attempt?
    /// Start of the last backup that made a snapshot, complete or not. For ``Schedule``.
    public private(set) var lastSnapshot: Date?
    /// Start of the last complete backup. Files changed after this moment may not be in it.
    public private(set) var lastComplete: Date?
    /// When the next tidy-up is due: a check for damage and, only if there is none, the removal of old
    /// backups. Nil if it is due now.
    public private(set) var nextTidyUp: Date?
    /// How many checks have found no damage. It decides which part of the stored data the next one reads,
    /// so a part in which there was damage is read again until it is fine.
    public private(set) var cleanChecks = 0
    /// What the last check found, or nil if all was well. While there is damage, no backup counts as
    /// complete, because it may rely on data that is gone, and nothing is removed.
    public var damage: String?
    /// The space that must stay free on this Mac, until there is a snapshot. See ``BackupWatch``.
    public var spaceFloor: Int64?
    /// Why the last tidy-up could not remove old backups, except for damage.
    public var tidyUpProblem: String?
    /// What restic wrote during the last backup that we did not understand. Often harmless, such as
    /// the greeting of a server, but it could also mean that restic's output has changed.
    public var unexpectedOutput: [String] = []
    /// Start of the last run that was cut short, for example because the Mac was switched off. Nil
    /// again as soon as a later run has made a snapshot.
    public private(set) var cutShort: Date?

    /// Creates the status of a Mac that has never been backed up.
    public init() {}

    /// The part of a status that protects old backups: while there is damage, none is removed.
    public struct CheckRecord: Decodable, Sendable {
        var damage: String?
        var cleanChecks: Int
    }

    /// Creates an empty status that still knows what the checks have found.
    public init(_ record: CheckRecord) {
        damage = record.damage
        cleanChecks = record.cleanChecks
    }

    /// Takes note of an attempt. Only a complete backup moves ``lastComplete``.
    public mutating func record(_ attempt: Attempt) {
        lastAttempt = attempt
        switch attempt.outcome {
        case .complete:
            lastSnapshot = attempt.start
            lastComplete = attempt.start
            cutShort = nil
            spaceFloor = nil
        case .incomplete:
            lastSnapshot = attempt.start
            cutShort = nil
            spaceFloor = nil
        case .failed, .waitingForDisk:
            break
        }
    }

    /// Takes note of a run that ended without saying how. If its result is known, only the clean-up
    /// was cut short. That is still due, and nothing is missing.
    public mutating func recordCutShort(start: Date) {
        if lastAttempt?.start != start { cutShort = start }
    }
}

extension Status {
    /// How old the last complete backup may get before the user is warned: 3 days.
    public static let defaultLimit: TimeInterval = 3 * 24 * 60 * 60

    private static let day: TimeInterval = 24 * 60 * 60

    /// Whether to tidy up after this backup.
    public func isTidyUpDue(now: Date) -> Bool {
        guard let nextTidyUp else { return true }
        // Further away than a week means that the clock was wrong.
        return now >= nextTidyUp || nextTidyUp > now + 7 * Self.day
    }

    /// Takes note of a check that found no damage. The next one is due after a week.
    public mutating func recordCleanCheck() {
        damage = nil
        cleanChecks += 1
    }

    /// Plans the next tidy-up for in a week, or for tomorrow if the check has not ended well.
    public mutating func planTidyUp(now: Date, wasCheckClean: Bool) {
        nextTidyUp = now + (wasCheckClean ? 7 : 1) * Self.day
    }

    /// Makes the tidy-up due because of a sign of damage. While a problem is known, it stays at once a day.
    public mutating func suspectDamage(now: Date) {
        if let nextTidyUp, nextTidyUp > now + Self.day { self.nextTidyUp = nil }
    }

    /// Whether to warn that there is no recent complete backup. Also true if there is none at all.
    public func isCompleteBackupTooOld(now: Date, limit: TimeInterval = defaultLimit) -> Bool {
        guard let lastComplete else { return true }
        let age = now.timeIntervalSince(lastComplete)
        // A date in the future means that the clock was wrong, so the real age is unknown.
        return age < 0 || age > limit
    }

    /// The state in a few sentences. Unless the last attempt was complete, it also says how old the last
    /// complete backup is. Whatever the state, it says when that is too long ago.
    public func summary(now: Date, limit: TimeInterval = defaultLimit) -> String {
        var text = mainSummary(now: now, limit: limit)
        if let damage {
            text =
                "The stored backups are damaged, and some files may not be restorable: "
                + "\(Self.sentence(damage)) \(text)"
        }
        if let cutShort {
            text += " An earlier backup was cut short (\(Self.age(of: cutShort, now: now)))."
        }
        if let tidyUpProblem {
            text += " Old backups are not being removed: \(Self.sentence(tidyUpProblem))"
        }
        return text
    }

    private func mainSummary(now: Date, limit: TimeInterval) -> String {
        guard let lastAttempt else { return "No backup yet." }
        let age = Self.age(of: lastAttempt.start, now: now)
        let overdue =
            isCompleteBackupTooOld(now: now, limit: limit) ? " A new one is overdue." : ""
        let completeBackup =
            lastComplete.map { "Last complete backup: \(Self.age(of: $0, now: now)).\(overdue)" }
            ?? "There is no complete backup yet."
        switch lastAttempt.outcome {
        case .complete(let vanished):
            var text = "The last backup was complete (\(age))."
            if !vanished.isEmpty {
                let files = Self.count(vanished.count, "file was", "files were")
                text += " \(files) deleted or moved while it ran."
            }
            return text + overdue
        case .incomplete(let missed):
            let gap =
                missed.isEmpty
                ? "something may be missing"
                : Self.count(missed.count, "file or folder was", "files or folders were")
                    + " not backed up properly"
            return "The last backup is incomplete (\(age)): \(gap). \(completeBackup)"
        case .failed(let reason):
            return "The last backup failed (\(age)): \(Self.sentence(reason)) \(completeBackup)"
        case .waitingForDisk:
            return "Waiting for the backup disk to be connected. \(completeBackup)"
        }
    }

    /// Puts a message on one line, because restic's can have several.
    private static func sentence(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.hasSuffix(".") ? line : line + "."
    }

    /// Rounds down and never uses weeks, because "1 week ago" would hide up to 6 more days.
    private static func age(of date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        guard seconds >= 0 else { return "date unknown, the clock was wrong" }
        let minutes = Int(seconds / 60)
        switch minutes {
        case 0: return "just now"
        case ..<60: return count(minutes, "minute", "minutes") + " ago"
        case ..<(48 * 60): return count(minutes / 60, "hour", "hours") + " ago"
        default: return count(minutes / (24 * 60), "day", "days") + " ago"
        }
    }

    private static func count(_ number: Int, _ one: String, _ many: String) -> String {
        "\(number) \(number == 1 ? one : many)"
    }
}
