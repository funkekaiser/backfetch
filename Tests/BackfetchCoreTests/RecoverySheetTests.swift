import Testing

@testable import BackfetchCore

struct RecoverySheetTests {
    private let key = RecoveryKey.random()

    private func text(_ repository: String, region: String? = nil) -> String {
        RecoverySheet(repository: repository, region: region, key: key).text
    }

    @Test func hasEverythingForS3() {
        let text = text("s3:https://s3.example.com/bucket", region: "eu-central-1")
        #expect(text.contains("Repository:    s3:https://s3.example.com/bucket\n"))
        #expect(text.contains("Region:        eu-central-1\n"))
        #expect(text.contains("Recovery key:  \(key.text)\n"))
        #expect(text.contains("export RESTIC_REPOSITORY='s3:https://s3.example.com/bucket'\n"))
        #expect(text.contains("export AWS_DEFAULT_REGION='eu-central-1'\n"))
        #expect(text.contains("AWS_SECRET_ACCESS_KEY='secret key from your storage provider'\n"))
        #expect(text.contains("You also need a login at the storage provider"))
    }

    @Test func leavesOutWhatDoesNotApply() {
        let sftp = text("sftp://user@example.com:23/backup")
        #expect(sftp.contains("You also need a login at the storage provider"))
        #expect(sftp.contains("sftp://user@example.com:23/backup"))
        #expect(!sftp.contains("AWS_"))
        #expect(!sftp.contains("Region"))

        let disk = text(Destination.Folder.repository(at: "/Volumes/Backup/restic"))
        #expect(!disk.contains("login"))
        #expect(disk.contains("Connect the backup disk first."))
    }

    @Test(arguments: [
        ("sftp://user:hunter2@example.com/a", "sftp://user@example.com/a"),
        ("s3:https://id:hunter2@example.com/a", "s3:https://id@example.com/a"),
        ("sftp://user:p@hunter2@example.com/a", "sftp://user@example.com/a"),
        ("sftp://me@example.org:hunter2@example.com/a", "sftp://me@example.org@example.com/a"),
        ("sftp://user@example.com:23/a@b", "sftp://user@example.com:23/a@b"),
        ("s3:https://example.com:9000/a@b", "s3:https://example.com:9000/a@b"),
    ])
    func neverContainsAPasswordFromTheAddress(repository: String, expected: String) {
        let text = text(repository)
        #expect(!text.contains("hunter2"))
        #expect(text.contains("Repository:    \(expected)\n"))
    }
}
