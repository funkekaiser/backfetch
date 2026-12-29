import Foundation

/// What the folders of the volume with all backups are called: day, then time, then what was backed up.
///
/// Only the folders of days and times get names from us, and only that of a time can say more, such as "(incomplete)".
/// What is in them keeps its name.
public enum VolumeLayout {
    /// Something that was backed up, in the folder of a time.
    public struct Entry: Equatable, Sendable {
        /// The name of its folder.
        public var name: String
        /// The full ID of the snapshot that it is in.
        public var snapshotID: String
        /// The folder in the snapshot whose contents it shows.
        public var folder: String
        /// Whether the snapshot may not have this folder. The entry is then left out.
        public var mayBeMissing = false
    }

    /// The folder of a time.
    public struct Moment: Equatable, Sendable {
        /// Stays the same if the label of the snapshot changes, which gives it a new ID.
        public var id: String
        /// The name of the folder for the day.
        public var day: String
        /// The name of the folder in it.
        public var time: String
        /// When the backup was made.
        public var date: Date
        /// What it shows.
        public var entries: [Entry]
        /// What is wrong with the backup. Nil if nothing is.
        public var about: AboutBackup?
    }

    static let homeFolder = "Home Folder"

    /// The folders for these snapshots, oldest first. Those that are not backups of Backfetch are left out.
    ///
    /// - Parameter lastAttempt: what the ``Status`` knows about the last backup.
    public static func moments(
        for snapshots: [Snapshot], lastAttempt: Status.Attempt? = nil, timeZone: TimeZone
    ) -> [Moment] {
        var names: Set<String> = []
        return snapshots.filter { $0.isOurs && !$0.paths.isEmpty }
            .sorted { ($0.time, $0.id) < ($1.time, $1.id) }
            .map { snapshot in
                let text = snapshot.time.formatted(
                    Date.ISO8601FormatStyle(timeZone: timeZone).year().month().day()
                        .time(includingFractionalSeconds: false))
                let day = String(text.prefix(10))
                // A colon is not allowed in a name.
                let minute = String(text.dropFirst(11).prefix(5)).replacing(":", with: ".")
                // Two in the same minute, or in the hour that an autumn day has twice.
                var time = minute
                var number = 1
                while !names.insert("\(day)/\(time)").inserted {
                    number += 1
                    time = "\(minute) (\(number))"
                }
                return Moment(
                    id: snapshot.original ?? snapshot.id, day: day,
                    time: snapshot.isComplete ? time : "\(time) (incomplete)", date: snapshot.time,
                    entries: entries(of: snapshot),
                    about: AboutBackup(snapshot, lastAttempt: lastAttempt))
            }
    }

    private static func entries(of snapshot: Snapshot) -> [Entry] {
        // The only source is the home folder. Any others would not be left out in silence.
        snapshot.paths.enumerated().flatMap { index, path in
            let suffix = index == 0 ? "" : " (\(index + 1))"
            return [
                Entry(name: "\(homeFolder)\(suffix)", snapshotID: snapshot.id, folder: path),
                Entry(
                    name: "iCloud Drive\(suffix)", snapshotID: snapshot.id,
                    folder: "\(path)/Library/Mobile Documents/com~apple~CloudDocs",
                    mayBeMissing: true),
            ]
        }
    }

    /// The name of the volume, such as "Backups on T7".
    ///
    /// - Parameter place: what the user calls the place of the backups.
    public static func volumeName(for place: String) -> String {
        // Neither can be in the name of a folder, and Finder would show one as the other.
        let scalars = place.unicodeScalars.map { scalar -> Unicode.Scalar in
            let isAllowed =
                scalar != "/" && scalar != ":" && scalar.properties.generalCategory != .control
            return isAllowed ? scalar : "-"
        }
        var name = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
        if name.isEmpty { return "Backups" }
        // A name can have 255 bytes, and more if it is written with separate accents.
        if name.decomposedStringWithCanonicalMapping.utf8.count > 200 {
            while name.decomposedStringWithCanonicalMapping.utf8.count > 200 { name.removeLast() }
            name += "…"
        }
        return "Backups on \(name)"
    }
}
