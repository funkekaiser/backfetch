import Foundation

/// How things are right now. The app and Terminal both show this, in the same words.
public enum Situation: Equatable, Sendable {
    /// There are no settings yet.
    case notSetUp
    /// A backup is running, with how far it has got if that is known, and the status from before.
    case running(BackupProgress?, Status)
    /// No backup is running.
    case idle(Status)

    /// The states of the dog in the menu bar.
    public enum Dog: Equatable, Sendable, CaseIterable {
        /// All is backed up.
        case asleep
        /// A backup is running.
        case backingUp
        /// Looking for damage, or making room.
        case checking
        /// The user has to do something.
        case needsAttention
    }

    /// The state of the dog. While a backup runs, it shows that. Problems are still in ``words(now:)`` then.
    public func dog(now: Date) -> Dog {
        switch self {
        case .notSetUp: .needsAttention
        case .running(let progress, _):
            switch progress?.phase {
            case .checking, .makingRoom: .checking
            case .preparing, .backingUp, nil: .backingUp
            }
        case .idle(let status): status.needsAttention(now: now) ? .needsAttention : .asleep
        }
    }

    /// The situation in a few sentences.
    public func words(now: Date) -> String {
        switch self {
        case .notSetUp:
            return "Backfetch is not set up yet. Open the app to choose where your backups go."
        case .running(let progress, let status):
            let activity = Self.words(for: progress)
            return status.needsAttention(now: now)
                ? "\(activity) \(Self.words(for: status, now: now))" : activity
        case .idle(let status):
            return Self.words(for: status, now: now)
        }
    }

    private static func words(for progress: BackupProgress?) -> String {
        switch progress?.phase {
        case nil: return "A backup is running."
        case .preparing: return "Getting ready to back up."
        case .checking: return "Checking the stored backups for damage."
        case .makingRoom: return "Making room for new backups."
        case .backingUp:
            guard let counters = progress?.counters else { return "Backing up." }
            // Always written the English way, like the words around them.
            let english = Locale(identifier: "en_US")
            let files = [counters.filesDone, counters.totalFiles].map {
                $0.formatted(.number.locale(english))
            }
            let bytes = [counters.bytesDone, counters.totalBytes].map {
                $0.formatted(.byteCount(style: .file, spellsOutZero: false).locale(english))
            }
            return "Backing up: \(files[0]) of \(files[1]) files, \(bytes[0]) of \(bytes[1])."
        }
    }

    private static func words(for status: Status, now: Date) -> String {
        status.lastComplete == nil ? firstBackup(status) : status.summary(now: now)
    }

    /// Until there is a complete backup, what is in the way matters more than when the last try was.
    private static func firstBackup(_ status: Status) -> String {
        var sentences = ["Your first backup is not complete yet."]
        if let damage = status.damage {
            sentences.append("The stored backups are damaged: \(sentence(damage))")
        }
        switch status.lastAttempt?.outcome {
        case .incomplete(let missed) where !missed.isEmpty:
            let names = missed.prefix(3).map { "“\($0.path)”" }.joined(separator: ", ")
            let others = missed.count > 3 ? " and \(missed.count - 3) more" : ""
            sentences.append("Not backed up properly: \(names)\(others).")
        case .incomplete where status.damage == nil:
            sentences.append("Something may be missing from it.")
        case .failed(let reason):
            sentences.append("The last try failed: \(sentence(reason))")
        case .waitingForDisk:
            sentences.append("Connect the backup disk to go on.")
        // A complete one is only possible here if the clock or the file is wrong.
        case .incomplete, .complete, nil:
            break
        }
        if status.cutShort != nil { sentences.append("An earlier try was cut short.") }
        if let problem = status.tidyUpProblem {
            sentences.append("Old backups are not being removed: \(sentence(problem))")
        }
        return sentences.joined(separator: " ")
    }

    /// Puts a message on one line, because restic's can have several.
    private static func sentence(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.hasSuffix(".") ? line : line + "."
    }
}

extension Status {
    /// Whether something is wrong that the user should know about at once. A disk that is not connected is
    /// not, until the last complete backup is too old.
    public func needsAttention(now: Date) -> Bool {
        if damage != nil || tidyUpProblem != nil || isCompleteBackupTooOld(now: now) { return true }
        switch lastAttempt?.outcome {
        case .incomplete, .failed: return true
        case .complete, .waitingForDisk, nil: return false
        }
    }
}
