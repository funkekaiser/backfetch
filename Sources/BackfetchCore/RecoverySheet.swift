import Foundation

/// The page to print, for restoring without this Mac and without Backfetch. For a server or cloud
/// storage, a login there is needed too, and the sheet says so.
public struct RecoverySheet: Sendable {
    /// Where the backup lives, as restic writes it.
    public let repository: String
    /// The region, for S3 storage that has one.
    public let region: String?
    /// The repository password.
    public let key: RecoveryKey

    /// Creates a sheet. It has no place for S3 or SSH keys on purpose: whoever finds the sheet
    /// must not be able to delete the backup with it.
    public init(repository: String, region: String?, key: RecoveryKey) {
        // Should the address contain a password after all, leave it out.
        self.repository = repository.replacing(#/://([^/:]*):[^/]*@/#) { "://\($0.output.1)@" }
        self.region = region
        self.key = key
    }

    /// The sheet as plain text.
    public var text: String {
        let complete = Retention.complete
        let isS3 = repository.hasPrefix("s3:")
        let isRemote = repository.hasPrefix("s3:") || repository.hasPrefix("sftp:")
        var lines = [
            "Backfetch recovery sheet",
            "",
            "Keep this sheet somewhere other than on this Mac. Without the recovery key nobody can",
            "restore the backup. Anyone who has the key and can reach the backup can read it.",
            "",
            "Repository:    \(repository)",
        ]
        if let region { lines.append("Region:        \(region)") }
        lines += ["Recovery key:  \(key.text)", ""]
        if isRemote {
            lines += [
                "You also need a login at the storage provider or server. It is not on this sheet.",
                "",
            ]
        } else {
            lines += [
                "Connect the backup disk first. If it shows up under another name, change the path.",
                "",
            ]
        }
        lines += [
            "How to restore with Backfetch",
            "",
            "Open Backfetch on a new Mac. On the first page of its setup, choose \"Restore from an",
            "Existing Backup\".",
            "",
            "How to restore without Backfetch",
            "",
            "Install restic (https://restic.net), open Terminal and enter these commands. restic",
            "asks for the password: that is the recovery key, including the dashes.",
            "",
            "    export RESTIC_REPOSITORY=\(Self.quoted(repository))",
        ]
        if isS3 {
            if let region { lines.append("    export AWS_DEFAULT_REGION=\(Self.quoted(region))") }
            lines += [
                "    export AWS_ACCESS_KEY_ID='access key from your storage provider'",
                "    export AWS_SECRET_ACCESS_KEY='secret key from your storage provider'",
            ]
        }
        lines += [
            "",
            "List the backups. Those without the tag \"\(complete)\" may have gaps:",
            "",
            "    restic snapshots --tag \(Retention.tag)",
            "",
            "Restore the newest complete backup into a new folder in your home folder. For another",
            "one, replace \"latest\" with its ID from the list. If the folder exists already, nothing",
            "is restored: change its name in the first line and enter both lines again.",
            "",
            "    export FOLDER=\"$HOME/Restored by restic\"",
            // restic would overwrite files in a folder that exists.
            "    mkdir \"$FOLDER\" && restic restore latest"
                + " --tag \(Retention.tag),\(complete) --target \"$FOLDER\"",
            "",
            "If this ends with errors, a part of the stored data may be damaged. Try an older backup.",
            "",
        ]
        return lines.joined(separator: "\n")
    }

    /// Makes the shell take the text literally.
    private static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}
