import CryptoKit
import Foundation

/// Which old backups are kept, and the tags of the snapshots that decide it.
///
/// A new snapshot has only ``tag``. Once the result of its backup is known, one call adds ``finished`` and
/// what was missed. restic thins out only finished snapshots, and those with different tags separately. So
/// a snapshot can only be replaced by a later one that missed exactly the same.
public enum Retention {
    /// On every snapshot that Backfetch makes.
    public static let tag = "backfetch"
    /// The result of the backup is known, so the snapshot may be removed one day.
    public static let finished = "finished"
    /// Nothing was missed.
    public static let complete = "complete"

    /// The last backup of each of this many hours, counting only hours that have one.
    static let hourly = 168
    /// The same for days. For months there is no limit.
    static let daily = 30

    /// The tags for the snapshot of a backup, or nil if it must never be removed: something was missed that
    /// cannot be named, so no other backup is known to have missed the same.
    ///
    /// - Parameter namesEveryGap: see ``BackupReport/namesEveryGap(exitCode:)``.
    public static func label(for result: BackupResult, namesEveryGap: Bool) -> [String]? {
        switch result {
        case .complete:
            return [finished, complete]
        case .incomplete(_, let missed) where namesEveryGap && !missed.isEmpty:
            // Without the reasons, which can be worded differently each time.
            let list = Set(missed.map { ($0.hasDoubtfulCopy ? "doubtful " : "missing ") + $0.path })
            let bytes = list.map { Array($0.utf8) + [0] }.sorted {
                $0.lexicographicallyPrecedes($1)
            }
            let hash = SHA256.hash(data: Data(bytes.joined()))
            return [
                finished, "missed-" + hash.prefix(8).map { String(format: "%02x", $0) }.joined(),
            ]
        case .incomplete, .failed:
            return nil
        }
    }

    /// Arguments that make restic remove old backups. This is the only command in Backfetch that can remove
    /// a finished backup, and only `Repository.tidyUp` runs it.
    public static let forgetArguments = [
        "forget", "--tag", "\(tag),\(finished)", "--group-by", "host,tags",
        "--keep-hourly", "\(hourly)", "--keep-daily", "\(daily)", "--keep-monthly", "unlimited",
    ]
}
