import Foundation

/// The page to print, for restoring without this Mac and without Backfetch. For a server or cloud
/// storage, a login there is needed too, and the sheet says so.
public struct RecoverySheet: Sendable {
    /// Something to type into the form of Backfetch, with the name that it has there.
    public struct Field: Equatable, Sendable {
        /// The name in the form.
        public let name: String
        /// What to type.
        public let value: String
    }

    /// Where the backup lives, for the form.
    public let place: [Field]
    /// The same, as restic writes it.
    let repository: String
    /// The region, for S3 storage.
    private let region: String?
    /// The repository password.
    public let key: RecoveryKey

    // The sheet has no place for S3 or SSH keys on purpose: whoever finds it must not be able to delete the
    // backup with it.

    /// Creates a sheet for a folder on a disk, with its present full path.
    public init(folder: String, key: RecoveryKey) {
        place = [Field(name: "Backup folder", value: folder)]
        repository = Destination.Folder.repository(at: folder)
        region = nil
        self.key = key
    }

    /// Creates a sheet for a folder on a server.
    public init(server: Destination.SFTP, key: RecoveryKey) {
        place = [
            Field(name: "Server", value: server.host), Field(name: "Port", value: "\(server.port)"),
            Field(name: "User name", value: server.user), Field(name: "Folder", value: server.path),
        ]
        repository = server.repository
        region = nil
        self.key = key
    }

    /// Creates a sheet for S3 storage.
    public init(storage: Destination.S3, key: RecoveryKey) {
        place =
            [
                Field(name: "Address", value: storage.endpoint),
                Field(name: "Region", value: storage.region),
                Field(name: "Bucket", value: storage.bucket),
            ] + (storage.prefix.map { [Field(name: "Folder", value: $0)] } ?? [])
        repository = storage.repository
        region = storage.region
        self.key = key
    }

    /// Something to do in Terminal.
    public struct Step: Sendable {
        /// What it is for.
        public let text: String
        /// What to enter, one line each.
        public let commands: [String]
    }

    private var isOnDisk: Bool { repository.hasPrefix("local:") }

    /// What is needed besides this sheet.
    public var alsoNeeded: String {
        isOnDisk
            ? "Connect the backup disk first."
            : "You also need a login at the storage provider or server. "
                + "It is not on this sheet."
    }

    /// How to restore with restic alone.
    public var steps: [Step] {
        let complete = Retention.complete
        var settings = ["export RESTIC_REPOSITORY=\(Self.quoted(repository))"]
        if let region {
            settings += [
                "export AWS_DEFAULT_REGION=\(Self.quoted(region))",
                "export AWS_ACCESS_KEY_ID='access key from your storage provider'",
                "export AWS_SECRET_ACCESS_KEY='secret key from your storage provider'",
            ]
        }
        return [
            Step(
                text: "Tell restic where the backup is"
                    + (isOnDisk ? ". If the disk has a new name, use that one here:" : ":"),
                commands: settings),
            Step(
                text: "List the backups. Those without the tag “\(complete)” may have gaps:",
                commands: ["restic snapshots --tag \(Retention.tag)"]),
            Step(
                text: "Restore the newest complete backup into a new folder in your home folder. "
                    + "For another one, replace “latest” with its ID from the list. If the folder exists "
                    + "already, nothing is restored: change its name in the first line and enter both "
                    + "lines again.",
                commands: [
                    "export FOLDER=\"$HOME/Restored by restic\"",
                    // restic would overwrite files in a folder that exists.
                    "mkdir \"$FOLDER\" && restic restore latest"
                        + " --tag \(Retention.tag),\(complete) --target \"$FOLDER\"",
                ]),
        ]
    }

    /// Makes the shell take the text literally.
    private static func quoted(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}
