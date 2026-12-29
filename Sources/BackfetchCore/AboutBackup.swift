import Foundation

/// The text file in the folder of a time that says what is wrong with that backup. There is none if nothing is.
///
/// It only says what Backfetch knows, and is the only place for it: names of files and folders are never changed.
public struct AboutBackup: Equatable, Sendable {
    /// The name of the file.
    public static let fileName = "About this backup.txt"

    /// The full path of the home folder in the backup.
    var home: String
    /// Whether the backup was labelled as incomplete. Otherwise it has no label, because it was never finished.
    var isLabelled: Bool
    /// What was missed. Empty if that is not known (any more).
    var missed: [MissedItem]

    /// Nil if the backup is complete.
    ///
    /// - Parameter lastAttempt: from the ``Status``, which has a list of missed files only for the last backup.
    init?(_ snapshot: Snapshot, lastAttempt: Status.Attempt?) {
        if snapshot.isComplete { return nil }
        home = snapshot.paths.first ?? "/"
        isLabelled = snapshot.tags.contains(Retention.incomplete)
        missed = []
        // restic only keeps the full seconds.
        if let lastAttempt, abs(lastAttempt.start.timeIntervalSince(snapshot.time)) < 1,
            case .incomplete(let missed) = lastAttempt.outcome
        {
            self.missed = missed
        }
    }

    /// The contents of the file.
    ///
    /// - Parameter absent: the names of the folders that should be next to it, but are not in the backup.
    public func text(absent: [String]) -> String {
        var parts = [
            isLabelled || !missed.isEmpty
                ? "This backup is incomplete. Something you look for may be missing here but be in another one."
                : "This backup was not finished properly, so something may be missing. Look in another one too."
        ]
        parts += absent.map { "It has no “\($0)”." }
        if missed.isEmpty {
            parts.append(
                "Backfetch does not know what exactly is missing. It only keeps that list until the next backup."
            )
        } else {
            parts.append("Not backed up properly:")
            parts += missed.map { "\(name(of: $0.path))\n\(shown($0.explanation, home: home))" }
        }
        return parts.joined(separator: "\n\n") + "\n"
    }

    /// As it is called on the volume.
    private func name(of path: String) -> String {
        let name = shown(path, home: home)
        return name == "~" || name.hasPrefix("~/")
            ? VolumeLayout.homeFolder + name.dropFirst() : name
    }
}
