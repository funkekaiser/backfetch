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
    static let hourly = 168
    /// The same for days. For months there is no limit.
    static let daily = 30

    /// Arguments that make restic remove old backups. This is the only command in Backfetch that can remove
    /// a backup, and only `Repository.tidyUp` runs it.
    public static let forgetArguments = [
        "forget", "--tag", "\(tag),\(complete)", "--tag", "\(tag),\(incomplete)",
        "--group-by", "host,tags",
        "--keep-hourly", "\(hourly)", "--keep-daily", "\(daily)", "--keep-monthly", "unlimited",
    ]
}
