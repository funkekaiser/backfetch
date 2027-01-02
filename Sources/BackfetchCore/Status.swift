import Foundation

/// What Backfetch remembers about its backups, for the schedule and for the user.
public struct Status: Codable, Equatable, Sendable {
    /// One try to make a backup.
    public struct Attempt: Codable, Equatable, Sendable {
        /// When the job wanted to begin, which is earlier than the start if it had to wait for its turn. For
        /// ``Schedule``. Nil means at the start.
        public var asked: Date?
        /// When it started.
        public var start: Date
        /// When it ended.
        public var end: Date
        /// What came of it.
        public var outcome: Outcome

        /// Creates an attempt.
        public init(asked: Date? = nil, start: Date, end: Date, outcome: Outcome) {
            self.asked = asked
            self.start = start
            self.end = end
            self.outcome = outcome
        }
    }

    /// What came of an attempt: one of the three backup results, or no backup because it was stopped or has to
    /// wait. Snapshot IDs are not kept, because tagging a snapshot changes its ID.
    public enum Outcome: Codable, Equatable, Sendable {
        /// Everything is backed up, except files that were deleted or moved meanwhile.
        case complete(vanished: [String])
        /// There is a snapshot, but something is or may be missing from it.
        case incomplete(missed: [MissedItem])
        /// There is no usable snapshot. The details are missing in a status from an older version.
        case failed(reason: String, details: String? = nil)
        /// The user or a shutdown has stopped it before there was a snapshot. Nobody knows which of the two it was.
        case stopped
        /// The backup disk is not connected.
        case waitingForDisk
        /// This Mac was online only through a hotspot, which often costs money or has little data. Only for a server or
        /// cloud storage, and only if the user has not asked for the backup.
        case waitingForWiFi

        /// Whether the location was away, or not to be used at that moment. Nothing is wrong then until the last complete
        /// backup is too old.
        public var isWaiting: Bool { self == .waitingForDisk || self == .waitingForWiFi }

        /// Takes over the result of a backup that ran.
        ///
        /// - Parameter isDamaged: whether the repository is known to be damaged. Then no backup is
        ///   complete, because it may rely on data that is gone.
        public init(_ result: BackupResult, isDamaged: Bool) {
            switch result {
            case .complete where isDamaged: self = .incomplete(missed: [])
            case .complete(_, let vanished): self = .complete(vanished: vanished)
            case .incomplete(_, let missed): self = .incomplete(missed: missed)
            case .failed(let reason, let details):
                self = .failed(reason: reason, details: details)
            }
        }
    }

    /// The last attempt, whatever came of it.
    public private(set) var lastAttempt: Attempt?
    /// Start of the last backup that made a snapshot, complete or not.
    public private(set) var lastSnapshot: Date?
    /// Start of the last complete backup. Files changed after this moment may not be in it.
    public private(set) var lastComplete: Date?
    /// The last attempt that failed, if there was no snapshot since. One that was stopped only if nothing was wrong
    /// before it, because a stop solves nothing. The attempts after it can be some that were stopped or only wait.
    private var lastFailure: Attempt?
    /// The incomplete backup before the attempts that were stopped or only wait, with what it missed. Nil if there is
    /// none.
    private var gapBeforeWait: Attempt?
    /// Set by ``beginTurn(at:)``. Nil also in a status from an older version.
    private var turnStart: Date?
    /// Start of the last turn, also if nothing is known about what came of it. For ``PlaceInLine``.
    var lastTurn: Date? { turnStart ?? lastFailure?.start ?? lastSnapshot }
    /// How many attempts in a row have failed. For ``Schedule``, which only has to know the first three. Neither
    /// waiting nor stopping a backup changes it. Nil is none, also in a status from an older version.
    private(set) var failures: Int?
    /// When the next tidy-up is due: a check for damage and, only if there is none, the removal of old
    /// backups. Nil if it is due now.
    public private(set) var nextTidyUp: Date?
    /// Whether the backups have to be checked because the server is another one, or because nobody knows any more whether it
    /// is. True until a check has found no damage.
    /// Otherwise nil, as in a status from an older version.
    private var isCheckNeeded: Bool?
    /// What the last check found, or nil if all was well. While there is damage, no backup counts as
    /// complete, because it may rely on data that is gone, and nothing is removed.
    public var damage: String?
    /// Why the last tidy-up could not remove old backups, or why that did not help, except for damage.
    public private(set) var tidyUpProblem: String?
    /// The words of restic or macOS about the ``tidyUpProblem``.
    private var tidyUpDetails: String?
    /// Nil if there is no ``tidyUpProblem``, or if it is of any other kind.
    private var tidyUpProblemKind: TidyUpProblemKind?

    /// The kinds of a ``tidyUpProblem`` that are treated in a special way.
    public enum TidyUpProblemKind: String, Codable, Sendable {
        /// Too little space on the backup disk, or too low a size limit. More space solves it.
        case space
        /// The user or a shutdown has stopped it.
        case stopped
        /// The same again and again.
        case stoppedAgain
        /// The check was stopped, but had already missed a file. A clean check settles it.
        case suspectedDamage
    }

    /// The size limit with which the last tidy-up had its problem, if a higher one could solve it.
    private var failedSizeLimit: Int64?

    /// Whether the first backup should have had its turn long ago. Never saved. See ``shown(addedOn:now:)``.
    private(set) var isFirstBackupOverdue: Bool?

    /// Creates the status of a Mac that has never been backed up.
    public init() {}

    /// The part of a status that protects old backups: while there is damage, none is removed.
    public struct CheckRecord: Decodable, Sendable {
        var damage: String?
    }

    /// Creates an empty status that still knows what the last check has found.
    public init(_ record: CheckRecord) {
        damage = record.damage
    }

    /// Takes note that a backup has its turn now. To be saved before it does anything: if the Mac loses power in the
    /// middle of it, nothing else says that it had one, and it would come first again after every restart.
    public mutating func beginTurn(at start: Date) {
        turnStart = start
    }

    /// Takes note of an attempt. Only a complete backup moves ``lastComplete``.
    public mutating func record(_ attempt: Attempt) {
        if !attempt.outcome.isWaiting, attempt.outcome != .stopped {
            gapBeforeWait = nil
        } else if let lastAttempt, case .incomplete = lastAttempt.outcome {
            gapBeforeWait = lastAttempt
        }
        lastAttempt = attempt
        switch attempt.outcome {
        case .complete:
            lastSnapshot = attempt.start
            lastComplete = attempt.start
            lastFailure = nil
            failures = nil
        case .incomplete:
            lastSnapshot = attempt.start
            lastFailure = nil
            failures = nil
        case .failed:
            lastFailure = attempt
            failures = min(failures ?? 0, 2) + 1
        case .stopped:
            if gapBeforeWait == nil, lastFailure == nil || lastFailure?.outcome == .stopped {
                lastFailure = attempt
            }
        case .waitingForDisk, .waitingForWiFi:
            break
        }
    }
}

extension Status {
    /// How old the last complete backup may get before the user is warned: a week. A disk or a server that is away for
    /// some days is normal, and a warning that comes too often is no longer read.
    private static let limit: TimeInterval = 7 * day
    private static let day: TimeInterval = 24 * 60 * 60

    /// Whether to tidy up after this backup: once a week, and at once if space runs out. While a problem is
    /// known, that has to wait for the planned time too, unless the size limit was raised since then.
    public func isTidyUpDue(
        now: Date, sizeLimit: Int64? = nil, isSpaceShort: @autoclosure () -> Bool = false
    ) -> Bool {
        guard let nextTidyUp else { return true }
        // Further away than a week means that the clock was wrong.
        if now >= nextTidyUp || nextTidyUp > now + 7 * Self.day { return true }
        if damage != nil { return false }
        if isRaised(sizeLimit) { return true }
        return tidyUpProblem == nil && isSpaceShort()
    }

    /// Whether the size limit is higher than the one with which the last tidy-up had its problem.
    private func isRaised(_ sizeLimit: Int64?) -> Bool {
        guard let sizeLimit, let failedSizeLimit else { return false }
        return sizeLimit > failedSizeLimit
    }

    /// The same status for the user, who may have raised the size limit since the last tidy-up. Then it does not wait
    /// for the planned time.
    ///
    /// - Parameter sizeLimit: the current one.
    public func shown(withSizeLimit sizeLimit: Int64?) -> Status {
        var status = self
        if damage == nil, isRaised(sizeLimit) { status.nextTidyUp = nil }
        return status
    }

    /// The same status for the user, who hears of it if the first backup has only waited for as long as a complete one
    /// may be old. Without it, nobody would notice that it never gets its turn, or that this Mac is never on Wi-Fi.
    ///
    /// - Parameter added: when the destination came into the list.
    public func shown(addedOn added: Date, now: Date) -> Status {
        var status = self
        if lastAttempt == nil || isFirstWaitingForWiFi, Self.isTooOld(added, now: now) {
            status.isFirstBackupOverdue = true
        }
        return status
    }

    /// Whether a backup had its turn after the last attempt and nothing is known about what came of it. If none is
    /// running, it was cut off, for example by a power cut. False before the first attempt: "No backup yet" says enough.
    public func hasTurnWithoutResult(now: Date) -> Bool {
        guard let turnStart, let lastAttempt else { return false }
        // A date in the future means that the clock was wrong.
        return turnStart > lastAttempt.start && turnStart <= now
    }

    /// The same status once such a backup was cut off. It counts like one that was stopped when the Mac was switched off.
    /// The app uses it at once. The next job saves it, or the start of its own turn would hide it, and the same problem
    /// would be news again after each of them.
    public func notingCutOff(now: Date) -> Status {
        guard hasTurnWithoutResult(now: now), let turnStart else { return self }
        var status = self
        status.record(.init(start: turnStart, end: turnStart, outcome: .stopped))
        return status
    }

    /// Takes note of a check that found no damage.
    public mutating func recordCleanCheck() {
        damage = nil
        isCheckNeeded = nil
        if tidyUpProblemKind == .suspectedDamage { forgetTidyUpProblem() }
    }

    /// Takes note of what came of a tidy-up and plans the next one.
    ///
    /// - Parameters:
    ///   - problem: for the user, or nil if there was none or the ``damage`` says it.
    ///   - kind: of the problem. Nil for any other.
    ///   - days: at most 7.
    ///   - sizeLimit: the current one, if a higher one could solve the problem.
    public mutating func planTidyUp(
        now: Date, problem: Explanation? = nil, kind: TidyUpProblemKind? = nil, inDays days: Double,
        sizeLimit: Int64? = nil
    ) {
        tidyUpProblem = problem?.words
        tidyUpDetails = problem?.details
        tidyUpProblemKind = kind
        failedSizeLimit = sizeLimit
        nextTidyUp = now + days * Self.day
    }

    /// Plans the next tidy-up for tomorrow, or leaves it due after ``requireCheck()``. A problem of the last one stays.
    public mutating func postponeTidyUp(now: Date) {
        nextTidyUp = isCheckNeeded == true ? nil : now + Self.day
    }

    /// Whether more space would solve the ``tidyUpProblem``.
    public var isTidyUpShortOfSpace: Bool { tidyUpProblemKind == .space }

    /// Takes note that there is enough space now. If the ``tidyUpProblem`` was another one, it stays, and so does the
    /// time of the next tidy-up.
    public mutating func recordEnoughSpace() {
        if isTidyUpShortOfSpace { forgetTidyUpProblem() }
    }

    private mutating func forgetTidyUpProblem() {
        tidyUpProblem = nil
        tidyUpDetails = nil
        tidyUpProblemKind = nil
        failedSizeLimit = nil
    }

    /// Takes note that the user or a shutdown has stopped the tidy-up. That solves nothing, so a problem that was
    /// there before stays.
    ///
    /// - Parameters:
    ///   - isDamageSuspected: then the next backup tries it again, and not only the one a day later. The same after
    ///     ``requireCheck()``.
    ///   - sizeLimit: the current one.
    public mutating func recordStoppedTidyUp(
        now: Date, isDamageSuspected: Bool = false, sizeLimit: Int64? = nil
    ) {
        var (problem, kind) = (tidyUpProblem, tidyUpProblemKind)
        if kind == .stopped {
            // Otherwise nobody would hear of damage or a full server.
            problem =
                "The clean-up was stopped several times. Leave this Mac on until a backup has ended."
            kind = .stoppedAgain
        } else if problem == nil {
            (problem, kind) = ("The last clean-up was stopped before it finished.", .stopped)
        }
        planTidyUp(
            now: now, problem: problem.map { Explanation($0, details: tidyUpDetails) }, kind: kind,
            inDays: isDamageSuspected || isCheckNeeded == true ? 0 : 1, sizeLimit: sizeLimit)
    }

    /// Takes note that a hotspot has cut off the tidy-up. It stays due, and that is no problem, unless none could end for
    /// two weeks after its time: nobody would hear of damage then.
    public mutating func recordTidyUpCutOffByHotspot(now: Date) {
        let due = nextTidyUp ?? now
        nextTidyUp = due
        guard !isTidyUpFailing, now.timeIntervalSince(due) > 14 * Self.day else { return }
        tidyUpProblem = Self.noTidyUpForWeeks
        tidyUpDetails = nil
        tidyUpProblemKind = nil
    }

    static let noTidyUpForWeeks =
        "For more than two weeks, no clean-up with its check for damage could finish, the last time because of a hotspot. "
        + "Leave this Mac on Wi-Fi until a backup has ended."

    /// Whether the tidy-up needs the user's attention. Not if it was only stopped, because nothing is wrong then.
    public var isTidyUpFailing: Bool {
        tidyUpProblem != nil && tidyUpProblemKind != .stopped
    }

    /// Makes the tidy-up due because of a sign of damage. While a problem is known, it stays at once a day.
    public mutating func suspectDamage(now: Date) {
        if let nextTidyUp, nextTidyUp > now + Self.day { self.nextTidyUp = nil }
    }

    /// Makes the tidy-up due, with its check. If that is stopped, it stays due. What is known about damage or a problem
    /// stays.
    public mutating func requireCheck() {
        nextTidyUp = nil
        isCheckNeeded = true
    }

    /// Whether to warn that there is no recent complete backup. Also true if there is none at all, unless the first one
    /// has not waited for Wi-Fi that long yet.
    public func isCompleteBackupTooOld(now: Date) -> Bool {
        lastComplete.map { Self.isTooOld($0, now: now) }
            ?? (!isFirstWaitingForWiFi || isFirstBackupOverdue == true)
    }

    /// Whether there is no complete backup yet, and nothing can be done about it at the moment.
    private var isFirstWaitingForWiFi: Bool {
        lastComplete == nil && decisiveAttempt?.outcome == .waitingForWiFi
    }

    /// What went wrong before the attempts that only wait. Waiting does not solve it.
    private var problemBeforeWait: Attempt? {
        lastAttempt?.outcome.isWaiting == true ? lastFailure ?? gapBeforeWait : nil
    }

    /// Whether something went wrong before the attempts that only wait.
    public var hasProblemBeforeWait: Bool { problemBeforeWait != nil }

    /// The last attempt that did more than wait, if anything is known about it.
    public var lastTry: Attempt? {
        lastAttempt?.outcome.isWaiting == true ? problemBeforeWait : lastAttempt
    }

    /// The attempt that says how things are. Waiting for Wi-Fi hides no problem from before, because the user may be able
    /// to solve it, such as refused access keys. A backup that was only stopped is none. Without its disk, connecting
    /// that comes first, whatever was wrong.
    private var decisiveAttempt: Attempt? {
        guard lastAttempt?.outcome == .waitingForWiFi, let problemBeforeWait,
            problemBeforeWait.outcome != .stopped
        else { return lastAttempt }
        return problemBeforeWait
    }

    /// What decides whether something is wrong. Not always that of the last attempt, see ``hasProblemBeforeWait``.
    public var decisiveOutcome: Outcome? { decisiveAttempt?.outcome }

    /// Whether the next backup waits for Wi-Fi, but that is not all there is to say.
    private var alsoWaitsForWiFi: Bool {
        lastAttempt?.outcome == .waitingForWiFi && decisiveOutcome != .waitingForWiFi
    }

    private static func isTooOld(_ date: Date, now: Date) -> Bool {
        let age = now.timeIntervalSince(date)
        // A date in the future means that the clock was wrong, so the real age is unknown.
        return age < 0 || age > limit
    }

    /// Only what is important now, in about three sentences, for the menu and for notifications: what happened, whether
    /// the backups are safe, and what to do. Whatever it leaves out is in the ``summary(now:isRunning:)``.
    public func brief(now: Date, isRunning: Bool = false) -> String {
        if damage != nil { return briefWithDamage(now: now, isRunning: isRunning) }
        guard let attempt = explainedAttempt else { return summary(now: now, isRunning: isRunning) }
        // Nothing went wrong with it.
        let isFine = attempt.outcome.isWaiting || lastComplete == attempt.start
        // Then the whole summary is short.
        if isFine, !hasProblemBeforeWait, !isTidyUpFailing {
            return summary(now: now, isRunning: isRunning)
        }
        var sentences: [String] = []
        if isFine, isTidyUpFailing, let tidyUpProblem {
            let why = Self.sentence(Explanation.brief(tidyUpProblem))
            sentences.append("Old backups are not being removed: \(why)")
        }
        if !isRunning || !attempt.outcome.isWaiting {
            sentences.append(Self.text(for: attempt, now: now, isBrief: true))
        }
        if alsoWaitsForWiFi, !isRunning { sentences.append("The next backup waits for Wi-Fi.") }
        if attempt.outcome.isWaiting, let problem = earlierProblem(now: now) {
            sentences.append(problem)
        }
        sentences += ageOfLastComplete(now: now, isBrief: !isFine)
        if !isFine, !isTidyUpProblemSaid, let briefTidyUpProblem {
            sentences.append(briefTidyUpProblem)
        }
        return sentences.joined(separator: " ")
    }

    /// The warning, and whatever else would make it sound as if new backups were made as usual.
    private func briefWithDamage(now: Date, isRunning: Bool) -> String {
        var sentences = [Self.damageWarning]
        let isOld = isCompleteBackupTooOld(now: now)
        switch decisiveOutcome {
        case .failed: sentences.append("New backups are failing too.")
        case .waitingForDisk where !isRunning:
            sentences.append("Connect the backup disk to go on.")
        // Without any names, it is only because of the damage.
        case .incomplete(let missed) where !missed.isEmpty && !isOld:
            sentences.append("The last backup is incomplete too.")
        case .complete, .incomplete, .stopped, .waitingForDisk, .waitingForWiFi, nil: break
        }
        if isOld, let lastComplete {
            sentences.append("Last complete backup: \(Self.age(of: lastComplete, now: now)).")
        } else if isOld, lastAttempt != nil {
            sentences.append("There is no complete backup yet.")
        }
        return sentences.joined(separator: " ")
    }

    /// What went wrong before the backup had to wait, without the reason.
    private func earlierProblem(now: Date) -> String? {
        if let lastFailure {
            return lastFailure.outcome == .stopped
                ? "The last backup was stopped before it was finished."
                : "The last backup failed (\(Self.age(of: lastFailure.start, now: now)))."
        }
        return lastSnapshot == lastComplete ? nil : "The last backup was incomplete."
    }

    /// - Parameter isBrief: says nothing about a complete backup of the last day.
    private func ageOfLastComplete(now: Date, isBrief: Bool = false) -> [String] {
        guard let lastComplete else {
            if lastAttempt == nil { return [] }
            return ["There is no complete backup yet."]
                + (isFirstBackupOverdue == true ? ["The first one is overdue."] : [])
        }
        let age = now.timeIntervalSince(lastComplete)
        if isBrief, age >= 0, age <= Self.day { return [] }
        var sentences: [String] = []
        if lastComplete != lastAttempt?.start {
            sentences.append("Last complete backup: \(Self.age(of: lastComplete, now: now)).")
        }
        if !isBrief, isCompleteBackupTooOld(now: now) { sentences.append("A new one is overdue.") }
        return sentences
    }

    /// The state with all that is known, the same for all places that show it: the most important problem first, and
    /// none left out. What exactly the check has found means nothing to the user, and is only in ``damage``.
    ///
    /// - Parameter isRunning: whether the next backup is running or waiting for its turn. It no longer waits for its disk or for
    ///   Wi-Fi then.
    public func summary(now: Date, isRunning: Bool = false) -> String {
        var sentences: [String] = []
        if damage != nil {
            sentences += [Self.damageWarning, "Old backups are being kept."]
        }
        if let lastAttempt = explainedAttempt {
            if !isRunning || !lastAttempt.outcome.isWaiting {
                sentences.append(Self.text(for: lastAttempt, now: now, isDamaged: damage != nil))
            }
        } else {
            sentences.append("No backup yet.")
            if isFirstBackupOverdue == true {
                sentences.append("The first one is overdue. If none starts soon, restart the Mac.")
            }
        }
        if alsoWaitsForWiFi {
            if !isRunning { sentences.append(Self.waitingForWiFi) }
        } else if lastAttempt?.outcome.isWaiting == true {
            // While it waits, that would not be said any more.
            if let problemBeforeWait {
                sentences.append(
                    Self.text(for: problemBeforeWait, now: now, isDamaged: damage != nil))
            } else if let lastSnapshot, lastSnapshot != lastComplete {
                sentences.append("The last backup was incomplete.")
            }
        }
        sentences += ageOfLastComplete(now: now)
        if !isTidyUpProblemSaid, let tidyUp = tidyUpSummary(now: now) { sentences.append(tidyUp) }
        return sentences.joined(separator: " ")
    }

    /// Whether the last backup failed for the same reason as the clean-up. Saying it twice helps nobody.
    private var isTidyUpProblemSaid: Bool {
        guard case .failed(let reason, _) = explainedAttempt?.outcome else { return false }
        return reason == tidyUpProblem
    }

    /// The last attempt for the user. If a full backup disk has stopped both the backup and the clean-up, the reason is
    /// that of the clean-up: the other one promises to make room.
    private var explainedAttempt: Attempt? {
        guard var attempt = decisiveAttempt, let tidyUpProblem,
            case .failed(let reason, let details) = attempt.outcome,
            FullDisk.isAboutBackupDisk(reason), FullDisk.isAboutBackupDisk(tidyUpProblem)
        else { return decisiveAttempt }
        attempt.outcome = .failed(reason: tidyUpProblem, details: details)
        return attempt
    }

    /// Why a backup failed, for a place next to the ``damageWarning``: without what contradicts or repeats that.
    static func reasonNextToDamage(_ reason: String) -> String {
        if FullDisk.isAboutBackupDisk(reason) { return FullDisk.explanationWithDamage }
        if reason == KnownCause.damagedData.words {
            return "Backfetch cannot read a part of the stored ones."
        }
        return [Explanation.noHarm, Explanation.mayBeHarmed].reduce(sentence(reason)) {
            $0.replacingOccurrences(of: $1 + " ", with: "")
        }
    }

    /// What restic or macOS said about everything that is wrong now. Means nothing to most users, so it is only shown
    /// to whoever asks for it.
    public var details: String? {
        var all = [damage].compactMap { $0 }
        if case .failed(_, let details?) = lastTry?.outcome {
            all.append(details)
        }
        if let tidyUpDetails, !all.contains(tidyUpDetails) { all.append(tidyUpDetails) }
        return all.isEmpty ? nil : all.joined(separator: "\n")
    }

    /// When the last complete backup was, in few words, for a list.
    public func lastCompleteText(now: Date) -> String {
        guard let lastComplete else { return "No complete backup yet" }
        return "Last complete backup: \(Self.age(of: lastComplete, now: now))"
    }

    /// The clean-up as the second problem. Nil if it is none.
    var briefTidyUpProblem: String? {
        isTidyUpFailing ? "Old backups are also not being removed." : nil
    }

    /// The part of the ``summary(now:isRunning:)`` about the ``tidyUpProblem``, if there is one.
    func tidyUpSummary(now: Date) -> String? {
        guard let tidyUpProblem else { return nil }
        let wait = nextTidyUp?.timeIntervalSince(now) ?? 0
        let next =
            if wait > 0 {
                "The next try is in \(Self.duration(wait)) at the earliest."
            } else if failedSizeLimit != nil {
                "The next backup tries to make room again."
            } else {
                "The next try is with the next backup."
            }
        return "Old backups are not being removed: \(Self.sentence(tidyUpProblem)) \(next)"
    }

    /// What matters while Backfetch is turned off. The status is nil if it cannot be read.
    ///
    /// - Parameter isBrief: with damage, nothing else is said.
    static func summary(turnedOff status: Status?, now: Date, isBrief: Bool) -> String {
        var sentences = ["No backups are being made, because you turned Backfetch off."]
        if isBrief, status?.damage != nil { return "\(sentences[0]) \(damageWarning)" }
        sentences.append("Your stored backups stay where they are.")
        guard let status else {
            sentences.append("Backfetch cannot read how the last backup went.")
            return sentences.joined(separator: " ")
        }
        if let lastComplete = status.lastComplete {
            sentences.append("Last complete backup: \(Self.age(of: lastComplete, now: now)).")
        } else {
            sentences.append("There is no complete backup yet.")
        }
        if status.damage != nil { sentences.append(Self.damageWarning) }
        return sentences.joined(separator: " ")
    }

    /// The guide for repairing damaged backups.
    public static let repairGuide = "\(projectPage)/blob/main/docs/repairing.md"

    /// What matters most while there is ``damage``.
    public static let damageWarning =
        "The last check found damage in your stored backups, so some files may not be restorable from them. The files "
        + "on this Mac are not affected. If this is your only backup location, add another one in Settings."

    /// Why a server or cloud storage waits. Said in the past, because nobody looks at the connection in between.
    public static let waitingForWiFi =
        "This Mac was online through a hotspot. The next backup starts within an hour of being back on Wi-Fi, or at once "
        + "with “Back Up Now”."

    /// Where to go on. For the window that this button opens, it has to be taken out.
    public static let whereMissedFilesAre =
        " “Show Missed Files…” in the Backfetch menu says why, and what you can do."

    private static func text(
        for attempt: Attempt, now: Date, isDamaged: Bool = false, isBrief: Bool = false
    ) -> String {
        let age = age(of: attempt.start, now: now)
        switch attempt.outcome {
        case .complete(let vanished):
            let files = count(vanished.count, "file was", "files were")
            return "The last backup was complete (\(age))."
                + (vanished.isEmpty ? "" : " \(files) deleted or moved while it ran.")
        case .incomplete(let missed) where missed.isEmpty:
            return isDamaged
                ? "The last backup counts as incomplete (\(age)), because it may need damaged data."
                : "The last backup is incomplete (\(age)). There is a backup, but something may be missing from it, "
                    + "and Backfetch does not know what. The next backup tries again."
        case .incomplete(let missed):
            let names = missed.prefix(3).map { "“\(onOneLine($0.path))”" }.joined(separator: ", ")
            let others = missed.count > 3 ? " and \(missed.count - 3) more" : ""
            return
                "The last backup is incomplete (\(age)). Not backed up properly: \(names)\(others)."
                + whereMissedFilesAre
        case .stopped:
            return
                "The last backup was stopped before it was finished (\(age)). This happens, for example, when the Mac "
                + "is switched off. Any backups made before are still there, and Backfetch starts the next one by itself."
        case .failed(let reason, _):
            let why =
                isDamaged
                ? reasonNextToDamage(reason)
                : sentence(isBrief ? Explanation.brief(reason) : reason)
            return "The last backup failed (\(age)): \(why)"
        case .waitingForDisk:
            return
                "Connect the backup disk to go on. The next backup then starts by itself."
        case .waitingForWiFi:
            return waitingForWiFi
        }
    }

    /// Puts a message on one line, because restic's can have several.
    static func sentence(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.hasSuffix(".") ? line : line + "."
    }

    /// Like ``duration(_:)``, it rounds down and never uses weeks, because "1 week ago" would hide up to 6 more days.
    private static func age(of date: Date, now: Date) -> String {
        let seconds = now.timeIntervalSince(date)
        guard seconds >= 0 else { return "date unknown, the clock was wrong" }
        return seconds < 60 ? "just now" : duration(seconds) + " ago"
    }

    private static func duration(_ seconds: TimeInterval) -> String {
        let minutes = Int(seconds / 60)
        switch minutes {
        case ..<60: return count(minutes, "minute", "minutes")
        case ..<(48 * 60): return count(minutes / 60, "hour", "hours")
        default: return count(minutes / (24 * 60), "day", "days")
        }
    }

    private static func count(_ number: Int, _ one: String, _ many: String) -> String {
        "\(number) \(number == 1 ? one : many)"
    }
}
