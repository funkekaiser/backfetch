/// Which old backups are kept, and the labels that decide it. A label is one of restic's tags.
///
/// A new snapshot has only ``tag``. Once the result of its backup is known, it gets a label. restic thins out
/// each label by itself, so an incomplete backup never replaces a complete one. Without a label, for example
/// after a crash, a snapshot is never removed.
public enum Retention {
    /// On every snapshot that Backfetch makes.
    public static let tag = "backfetch"
    /// Nothing was missed.
    public static let complete = "complete"
    /// Something was missed.
    public static let incomplete = "incomplete"

    /// The last backup of each of this many hours, counting only hours that have one.
    static let hourly = 24
    /// The same for days. For weeks there is no limit.
    static let daily = 30

    /// Arguments that make restic thin out old backups. Only `Repository.tidyUp` runs this.
    public static let forgetArguments = [
        "forget", "--tag", "\(tag),\(complete)", "--tag", "\(tag),\(incomplete)",
        "--group-by", "host,tags",
        "--keep-hourly", "\(hourly)", "--keep-daily", "\(daily)", "--keep-weekly", "unlimited",
    ]

    /// The backups that may go when space runs out, oldest first. Never one without a label, the newest
    /// complete one, or one from the newest ``daily`` days that have a backup. None before the first complete
    /// backup.
    ///
    /// - Parameter snapshots: all that are in the repository.
    public static func removable(_ snapshots: [Snapshot]) -> [Snapshot] {
        let backups = snapshots.filter {
            $0.isOurs && ($0.tags.contains(complete) || $0.tags.contains(incomplete))
        }
        guard let newestComplete = backups.filter(\.isComplete).max(by: { $0.time < $1.time })
        else { return [] }
        // In UTC, as for restic.
        func day(_ snapshot: Snapshot) -> Double {
            (snapshot.time.timeIntervalSince1970 / (24 * 60 * 60)).rounded(.down)
        }
        let recentDays = Set(Set(backups.map(day)).sorted(by: >).prefix(daily))
        return backups.filter { !recentDays.contains(day($0)) && $0.id != newestComplete.id }
            .sorted { $0.time < $1.time }
    }
}
