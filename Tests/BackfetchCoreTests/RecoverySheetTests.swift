import Testing

@testable import BackfetchCore

struct RecoverySheetTests {
    private let key = RecoveryKey.random()

    private func storage(prefix: String?) throws -> Destination.S3 {
        try .init(
            endpoint: "https://s3.example.com", bucket: "anna", prefix: prefix,
            region: "eu-central-1")
    }

    private func commands(_ sheet: RecoverySheet) -> [String] { sheet.steps.flatMap(\.commands) }

    /// With the names that the form for restoring has.
    @Test func hasEverythingForS3() throws {
        let sheet = RecoverySheet(storage: try storage(prefix: "my mac"), key: key)
        #expect(
            sheet.place == [
                .init(name: "Address", value: "https://s3.example.com"),
                .init(name: "Region", value: "eu-central-1"),
                .init(name: "Bucket", value: "anna"), .init(name: "Folder", value: "my mac"),
            ])
        #expect(sheet.key.text == key.text)
        let commands = commands(sheet)
        #expect(
            commands.contains("export RESTIC_REPOSITORY='s3:https://s3.example.com/anna/my%20mac'"))
        #expect(commands.contains("export AWS_DEFAULT_REGION='eu-central-1'"))
        #expect(
            commands.contains(
                "export AWS_SECRET_ACCESS_KEY='secret key from your storage provider'")
        )
        #expect(sheet.alsoNeeded.contains("You also need a login at the storage provider"))
        #expect(
            RecoverySheet(storage: try storage(prefix: nil), key: key).place.map(\.name)
                == ["Address", "Region", "Bucket"])
    }

    @Test func leavesOutWhatDoesNotApply() throws {
        let server = try Destination.SFTP(
            user: "anna", host: "example.com", port: 23, path: "/backups/mac",
            hostKey: #require(
                SSHHostKey(
                    rawValue:
                        "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcH"
                )))
        let sftp = RecoverySheet(server: server, key: key)
        #expect(sftp.place.map(\.value) == ["example.com", "23", "anna", "/backups/mac"])
        #expect(sftp.alsoNeeded.contains("You also need a login at the storage provider"))
        #expect(
            sftp.steps[0].commands
                == ["export RESTIC_REPOSITORY='sftp://anna@example.com:23//backups/mac'"])
        #expect(!sftp.steps[0].text.contains("disk"))

        let disk = RecoverySheet(folder: "/Volumes/Backup/Backfetch", key: key)
        #expect(disk.place.map(\.value) == ["/Volumes/Backup/Backfetch"])
        #expect(disk.alsoNeeded == "Connect the backup disk first.")
        #expect(disk.steps[0].text.contains("If the disk has a new name"))
    }
}
