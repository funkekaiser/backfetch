import Foundation

/// The text file in the folder of a time that says what is wrong with that backup. There is none if nothing is.
///
/// It only says what Backfetch knows, and is the only place for it: names of files and folders are never changed.
public struct AboutBackup: Equatable, Sendable {
    /// The name of the file.
    public static let fileName = "About this backup.txt"

    /// What is wrong.
    enum Problem {
        /// It was labelled as incomplete.
        case incomplete
        /// It has no label, because it was never finished.
        case unfinished
        /// It was labelled as complete, but then the check has found damage.
        case damaged
    }

    var problem: Problem
    /// The full path of the home folder in the backup.
    var home: String
    /// What was missed. Empty if that is not known (any more).
    var missed: [MissedItem]
    /// Whether there was a later attempt, so that the list of missed files is gone.
    var isListGone: Bool

    /// Nil if nothing is wrong with the backup, as far as it is known.
    ///
    /// - Parameter lastAttempt: from the ``Status``, which has a list of missed files only for the last backup.
    init?(_ snapshot: Snapshot, lastAttempt: Status.Attempt?) {
        let age = lastAttempt?.start.timeIntervalSince(snapshot.time)
        var known: [MissedItem]?
        // restic only keeps the full seconds.
        if let age, abs(age) < 1, case .incomplete(let missed) = lastAttempt?.outcome {
            known = missed
        }
        if snapshot.isComplete {
            // Only damage changes the result after the label, and then nobody knows which files it is about.
            guard known == [] else { return nil }
            problem = .damaged
        } else {
            problem = snapshot.tags.contains(Retention.incomplete) ? .incomplete : .unfinished
        }
        home = snapshot.paths.first ?? "/"
        missed = known ?? []
        isListGone = age.map { $0 >= 1 } ?? false
    }

    /// The contents of the file.
    ///
    /// - Parameter absent: the names of the folders that should be next to it, but are not in the backup.
    public func text(absent: [String]) -> String {
        if problem == .damaged {
            return
                "Some data in this backup location is damaged, so some files of this backup may not open. Look in another one too.\n"
        }
        var parts = [
            problem == .incomplete || !missed.isEmpty
                ? "This backup is incomplete. Something you look for may be missing here but be in another one."
                : "This backup was not finished properly, so something may be missing. Look in another one too."
        ]
        parts += absent.map { "It has no “\($0)”." }
        if missed.isEmpty {
            parts.append(
                "Backfetch does not know what exactly is missing."
                    + (problem == .incomplete && isListGone
                        ? " It only keeps that list until the next backup." : ""))
        } else {
            parts.append("Not backed up properly:")
            parts += missed.map {
                let why = Explanation($0.explanation, details: $0.details)
                return "\(name(of: $0.path))\n\(shown(why.full, home: home))"
            }
        }
        return parts.joined(separator: "\n\n") + "\n"
    }

    /// As it is called on the volume.
    private func name(of path: String) -> String {
        let name = shown(onOneLine(path), home: home)
        return name == "~" || name.hasPrefix("~/")
            ? VolumeLayout.homeFolder + name.dropFirst() : name
    }
}
