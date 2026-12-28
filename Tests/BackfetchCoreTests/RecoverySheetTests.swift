import Testing

@testable import BackfetchCore

struct RecoverySheetTests {
    private let key = RecoveryKey.random()

    private func storage(prefix: String?) throws -> Destination.S3 {
        try .init(
            endpoint: "https://s3.example.com", bucket: "anna", prefix: prefix,
            region: "eu-central-1")
    }

    /// With the names that the form for restoring has.
    @Test func hasEverythingForS3() throws {
        let sheet = RecoverySheet(storage: try storage(prefix: "my mac"), key: key)
        #expect(
            sheet.text.contains(
                """
                Address:        https://s3.example.com
                Region:         eu-central-1
                Bucket:         anna
                Folder:         my mac
                Recovery key:   \(key.text)

                """))
        #expect(
            sheet.text.contains(
                "export RESTIC_REPOSITORY='s3:https://s3.example.com/anna/my%20mac'\n"))
        #expect(sheet.text.contains("export AWS_DEFAULT_REGION='eu-central-1'\n"))
        #expect(
            sheet.text.contains("AWS_SECRET_ACCESS_KEY='secret key from your storage provider'\n"))
        #expect(sheet.text.contains("You also need a login at the storage provider"))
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
        let sftp = RecoverySheet(server: server, key: key).text
        #expect(
            sftp.contains(
                """
                Server:         example.com
                Port:           23
                User name:      anna
                Folder:         /backups/mac
                Recovery key:   \(key.text)

                """))
        #expect(sftp.contains("You also need a login at the storage provider"))
        #expect(sftp.contains("'sftp://anna@example.com:23//backups/mac'"))
        #expect(!sftp.contains("AWS_"))
        #expect(!sftp.contains("Region"))

        let disk = RecoverySheet(folder: "/Volumes/Backup/Backfetch", key: key).text
        #expect(disk.contains("Backup folder:  /Volumes/Backup/Backfetch\n"))
        #expect(!disk.contains("login"))
        #expect(disk.contains("Connect the backup disk first."))
    }
}
