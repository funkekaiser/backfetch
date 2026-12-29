import Foundation

/// How things are right now. The app and Terminal both show this, in the same words.
public enum Situation: Equatable, Sendable {
    /// There are no settings yet, or this destination is not in them.
    case notSetUp
    /// A backup is running or waiting for its turn, with how far it has got if that is known, and the status from
    /// before.
    case running(BackupProgress?, Status)
    /// No backup is running.
    case idle(Status)
    /// The same, but the only problem is that the user has stopped the last backup. Only the app knows that.
    case stopped(Status)
    /// The user has turned Backfetch off, so there are no backups. That is no problem. Without a status if that
    /// cannot be read, so that Backfetch can still be turned on again.
    case turnedOff(Status?)

    /// Whether the last check has found damage.
    public var isDamaged: Bool {
        switch self {
        case .notSetUp: false
        case .running(_, let status), .idle(let status), .stopped(let status):
            status.damage != nil
        case .turnedOff(let status): status?.damage != nil
        }
    }

    /// The lasting status, if there is one.
    public var status: Status? {
        switch self {
        case .notSetUp: nil
        case .running(_, let status), .idle(let status), .stopped(let status): status
        case .turnedOff(let status): status
        }
    }

    /// How far the running backup is. Nil if none is running, or if it waits for its turn.
    public var progressWords: String? {
        guard case .running(let progress, _) = self, !isWaiting else { return nil }
        return Self.words(for: progress)
    }

    /// The states of the dog in the menu bar.
    public enum Dog: Equatable, Sendable, CaseIterable {
        /// Nothing is wrong.
        case asleep
        /// A backup is running.
        case backingUp
        /// Looking for damage, or making room.
        case checking
        /// The user has to do something.
        case needsAttention
    }

    /// Whether the backup waits until another one has ended. It can be stopped like a running one.
    public var isWaiting: Bool {
        guard case .running(let progress, _) = self else { return false }
        return progress?.phase == .waiting
    }

    /// Whether something is wrong, also while a backup runs.
    public func needsAttention(now: Date) -> Bool {
        switch self {
        case .notSetUp, .stopped, .turnedOff: false
        case .idle(let status): status.needsAttention(now: now)
        case .running(_, let before):
            // Nothing is wrong yet while the very first backup runs, unless it has not even had its turn for days.
            before.lastAttempt == nil
                ? isWaiting && before.isFirstBackupOverdue == true
                : before.needsAttention(now: now)
        }
    }

    /// The state of the dog. While a backup runs, it shows that. Problems are still in ``words(now:)`` then. While it
    /// only waits, which can take days, a problem shows.
    public func dog(now: Date) -> Dog {
        switch self {
        case .notSetUp, .stopped, .turnedOff: .asleep
        case .running(let progress, _):
            switch progress?.phase {
            case .waiting: needsAttention(now: now) ? .needsAttention : .asleep
            case .checking, .makingRoom: .checking
            case .preparing, .backingUp, nil: .backingUp
            }
        case .idle: needsAttention(now: now) ? .needsAttention : .asleep
        }
    }

    /// The situation in very few words, to stand above ``words(now:)``.
    public func title(now: Date) -> String {
        switch self {
        case .notSetUp: return "Not set up yet"
        case .stopped: return "Stopped"
        case .turnedOff: return "Turned off"
        case .running where isWaiting: return "Waiting for its turn"
        case .running, .idle: break
        }
        switch dog(now: now) {
        case .backingUp: return "Backing up"
        case .checking: return "Checking and tidying up"
        case .needsAttention: return "Needs your attention"
        case .asleep:
            if case .idle(let status) = self, case .waitingForDisk = status.lastAttempt?.outcome {
                return "Waiting for the backup disk"
            }
            return "Backed up"
        }
    }

    /// The situation in a few sentences. With damage, only the most important ones: see ``details(now:)``.
    public func words(now: Date) -> String {
        words(now: now) { status, isRunning in
            if status.damage == nil { return status.summary(now: now, isRunning: isRunning) }
            switch status.lastAttempt?.outcome {
            // That is no failure.
            case .failed(Status.stoppedBackup, _): return Status.damageWarning
            case .failed(let reason, _):
                return
                    "\(Status.damageWarning) New backups are failing too: \(Status.reasonNextToDamage(reason))"
            case .waitingForDisk where !isRunning:
                return "\(Status.damageWarning) Connect the backup disk to go on."
            case .complete, .incomplete, .waitingForDisk, nil: return Status.damageWarning
            }
        }
    }

    /// Everything that is known about the backups. The same as ``words(now:)`` if there is no damage.
    public func details(now: Date) -> String {
        words(now: now) { $0.summary(now: now, isRunning: $1) }
    }

    /// - Parameter status: also gets whether a backup is running or waiting.
    private func words(now: Date, for status: (Status, Bool) -> String) -> String {
        switch self {
        case .notSetUp:
            "Choose where your backups go, and Backfetch does the rest."
        case .running(let progress, let before):
            before.needsAttention(now: now)
                ? "\(Self.words(for: progress)) \(status(before, true))" : Self.words(for: progress)
        case .idle(let current): status(current, false)
        case .stopped(let status):
            "You stopped the last backup. Backfetch starts the next one by itself."
                + (status.lastComplete == nil ? " There is no complete backup yet." : "")
                + (status.tidyUpSummary(now: now).map { " " + $0 } ?? "")
        case .turnedOff(let status): Status.summary(turnedOff: status, now: now)
        }
    }

    private static func words(for progress: BackupProgress?) -> String {
        switch progress?.phase {
        case nil: return "This can take a while."
        case .waiting:
            return "Another backup is running. This one starts by itself when that has ended."
        case .preparing: return "Getting ready to back up."
        case .checking: return "Checking the stored backups for damage."
        case .makingRoom: return "Making room for new backups."
        case .backingUp:
            guard let counters = progress?.counters else { return "This can take a while." }
            // Always written the English way, like the words around them.
            let english = Locale(identifier: "en_US")
            let files = [counters.filesDone, counters.totalFiles].map {
                $0.formatted(.number.locale(english))
            }
            let bytes = [counters.bytesDone, counters.totalBytes].map {
                $0.formatted(.byteCount(style: .file, spellsOutZero: false).locale(english))
            }
            return "\(files[0]) of \(files[1]) files, \(bytes[0]) of \(bytes[1])."
        }
    }
}

extension Status {
    /// Whether something is wrong that the user should know about at once. A disk that is not connected is
    /// not, until the last complete backup is too old.
    public func needsAttention(now: Date) -> Bool {
        if hasLastingProblem(now: now) || lastComplete == nil { return true }
        switch lastAttempt?.outcome {
        case .incomplete, .failed: return true
        case .complete, .waitingForDisk, nil: return false
        }
    }

    /// Whether something is wrong that has nothing to do with the last attempt. That there is no complete backup yet
    /// does not count: whoever stops the first one knows that.
    public func hasLastingProblem(now: Date) -> Bool {
        damage != nil || isTidyUpFailing || isFirstBackupOverdue == true
            || (lastComplete != nil && isCompleteBackupTooOld(now: now))
    }

    /// The most important problem in very few words, for a list. Nil if nothing ``needsAttention(now:)``.
    public func problemTitle(now: Date) -> String? {
        guard needsAttention(now: now) else { return nil }
        if damage != nil { return "The backups are damaged" }
        switch lastAttempt?.outcome {
        case .failed(Self.stoppedBackup, _): return "The last backup was stopped"
        case .failed: return "The last backup failed"
        case .incomplete: return "The last backup is incomplete"
        case .complete, .waitingForDisk, nil: break
        }
        if lastComplete == nil { return "No complete backup yet" }
        if isCompleteBackupTooOld(now: now) { return "The last complete backup is too old" }
        return "Old backups are not being removed"
    }
}
