/// Names of the files in our folder.
public enum FileName {
    /// The ``BackupSettings``.
    public static let config = "config.json"
    /// The ``Status``.
    public static let status = "status.json"
    /// The ``BackupProgress`` of a running backup.
    public static let progress = "progress.json"
    /// The ``SheetReminder``.
    public static let sheetReminder = "sheet-reminder.json"
    /// The ``Selection`` of a setup that is not finished. Never used for a backup.
    static let unfinishedChoice = "unfinished-choice.json"
}
