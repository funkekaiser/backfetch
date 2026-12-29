import Foundation
import Testing

@testable import BackfetchCore

/// Every message says what happened, whether the backups are safe, and what to do. The words of others are only details.
struct ExplanationTests {
    /// Real words of restic, ssh and storage providers.
    @Test(
        arguments: [
            (
                "unable to create lock in backend: open /Volumes/Disk/Backfetch/locks/57e3-tmp-137: no space left on device",
                .noSpace
            ),
            (
                "Stat: Get \"http://127.0.0.1:9/a/?location=\": dial tcp 127.0.0.1:9: connect: "
                    + "connection refused",
                .noConnection
            ),
            (
                "Stat: The request signature we calculated does not match the signature you provided. "
                    + "Check your key and signing method.",
                .loginRefused
            ),
            ("ssh: connect to host 127.0.0.1 port 9: Connection refused", .noConnection),
            ("ssh: connect to host backup.example.com port 22: Operation timed out", .noConnection),
            (
                "ssh: Could not resolve hostname nowhere.invalid: nodename nor servname provided, or not known",
                .noConnection
            ),
            (
                "Get \"https://s3.example.com\": dial tcp: lookup s3.example.com: no such host",
                .noConnection
            ),
            ("user@example.org: Permission denied (publickey).", .sshKeyRefused),
            ("user@example.org: Permission denied (publickey,password).", .sshKeyRefused),
            ("Host key verification failed.", .otherServerKey),
            (
                "Stat: The Access Key Id you provided does not exist in our records.",
                .loginRefused
            ),
            ("client.BucketExists: Access Denied.", .loginRefused),
        ] as [(String, KnownCause)])
    func aCauseIsOnlyNamedIfItIsCertain(reason: String, cause: KnownCause) {
        #expect(KnownCause(in: reason) == cause)
        let why = Explanation(restic: reason, exitCode: 1)
        #expect(why.words == cause.words && why.details == reason)
    }

    /// Each of these can have several causes.
    @Test(
        arguments: [
            "read /Volumes/Disk/data/00/a: input/output error", "open /a: permission denied",
            "operation timed out", "Connection closed by 127.0.0.1 port 22", "killed", nil,
        ])
    func anUnknownCauseIsCalledUnknown(reason: String?) {
        let why = Explanation(restic: reason, exitCode: 137)
        #expect(why.words.contains("does not know why"))
        #expect(why.details == reason ?? "restic stopped with exit code 137")
    }

    @Test func eachCauseSaysThatTheBackupsAreSafeAndWhatToDo() {
        for cause in KnownCause.allCases {
            #expect(cause.words.contains("does not harm the backups you have"))
            #expect(
                ["Check ", "Ask ", "Free up "].contains(where: cause.words.contains), "\(cause)")
        }
    }

    @Test func theDetailsStandApart() {
        #expect(Explanation("A.", details: "b").full == "A.\nDetails: b")
        #expect(Explanation("A.").full == "A.")
    }

    @Test func aFullMacIsNamed() {
        let why = Explanation(CocoaError(.fileWriteOutOfSpace))
        #expect(why.words == Explanation.fullMac && why.details != nil)
    }

    // MARK: - A disk that is full to the last byte

    @Test func theDiskThatStopsTheCleanUpIsNamed() {
        let onDisk = "open /Volumes/D/B/locks/1-tmp-2: no space left on device"
        let onMac = "write /tmp/restic-1: no space left on device"
        let (full, roomy) = (
            FullDisk.Space(free: 0, size: 100_000_000_000),
            FullDisk.Space(free: 50_000_000_000, size: 100_000_000_000)
        )
        func stopping(
            _ reason: String, _ folder: String?, _ disk: FullDisk.Space?, _ mac: FullDisk.Space?
        ) -> FullDisk? {
            FullDisk.stoppingCleanUp(reason: reason, folder: folder, backupDisk: disk, mac: mac)
        }
        #expect(stopping(onDisk, "/Volumes/D/B", full, roomy) == .backupDisk)
        // It names the file, so there is no doubt.
        #expect(stopping(onDisk, "/Volumes/D/B", full, full) == .backupDisk)
        #expect(stopping(onMac, "/Volumes/D/B", full, full) == .mac)
        #expect(stopping(onMac, nil, nil, full) == .mac)
        // A server, or nobody knows.
        #expect(stopping(onMac, nil, nil, roomy) == nil)
        #expect(stopping(onMac, "/Volumes/D/B", roomy, roomy) == nil)
        #expect(stopping("ciphertext verification failed", "/Volumes/D/B", full, full) == nil)
    }

    @Test func aFullDiskNeverLeadsToDeletingBackupsByHand() {
        let words = FullDisk.backupDisk.cleanUpExplanation
        #expect(words.contains("still there") && words.contains("empty the Trash"))
        #expect(words.contains("Never delete anything in the backup folder yourself"))
    }

    // MARK: - Status

    @Test func theSameReasonIsSaidOnce() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        var status = Status()
        status.planTidyUp(now: now, problem: Explanation("It is full.", details: "raw"), inDays: 0)
        status.record(
            .init(start: now, end: now, outcome: .failed(reason: "It is full.", details: "raw")))
        #expect(status.summary(now: now).ranges(of: "It is full.").count == 1)
        #expect(!status.summary(now: now).contains("raw"))
        #expect(status.details == "raw" && status.isTidyUpFailing)
        #expect(status.isTidyUpDue(now: now))

        status.record(.init(start: now, end: now, outcome: .failed(reason: "Other.")))
        #expect(status.summary(now: now).contains("not being removed: It is full."))
    }

    @Test func theDetailsAreSavedAndOldOnesStillLoad() throws {
        let new = Status.Outcome.failed(reason: "a", details: "b")
        let data = try JSONEncoder().encode(new)
        #expect(try JSONDecoder().decode(Status.Outcome.self, from: data) == new)
        let old = Data(#"{"failed":{"reason":"a"}}"#.utf8)
        #expect(
            try JSONDecoder().decode(Status.Outcome.self, from: old) == .failed(reason: "a"))
    }

    // MARK: - Files

    /// ``MissedItem`` tells ours from those of restic by the full stop.
    @Test func ourReasonsForMissedFilesAreShownAsTheyAre() throws {
        let time = FileState.Timestamp(seconds: 1_790_000_000, nanoseconds: 0)
        let large = ICloudFile(
            path: "/a",
            state: FileState(
                size: 50_000_000_000, modified: time, changed: time, isRegularFile: true,
                isICloudOnly: true, inode: 7))
        let plan = DownloadPlan(files: [large], freeSpace: 10_000_000_000)
        var finished = BackupReport(sources: ["/s"])
        finished.record(
            .summary(
                .init(snapshotID: "abc", filesProcessed: 1, bytesProcessed: 1, bytesAdded: 1)))
        guard case .incomplete(_, let absent) = finished.result(exitCode: 0) else {
            Issue.record("expected a missing source")
            return
        }
        let ours = plan.leftOut + [FragileFile.inUse("/b")] + absent
        #expect(ours.count == 3)
        for item in ours { #expect(item.explanation == item.reason && item.details == nil) }

        let raw = MissedItem(path: "/c", reason: "read /c: input/output error")
        #expect(raw.explanation.contains("does not know why") && raw.details == raw.reason)
    }

    // MARK: - Restoring

    @Test(
        arguments: [
            (nil, "write /new/a: no space left on device", "not enough space", true),
            (nil, "It is not in this backup.", "Try the same with another backup.", false),
            (
                "There were 2 errors", "ciphertext verification failed",
                "does not know why. Try again.", true
            ),
        ] as [(String?, String, String, Bool)])
    func anIncompleteRestoreSaysWhatToDo(
        reason: String?, item: String, advice: String, hasDetails: Bool
    ) throws {
        let result = RestoreResult.incomplete(
            missed: [.init(path: "/a", reason: item)], reason: reason)
        let why = try #require(result.explanation)
        #expect(why.words.contains(advice), "\(why.words)")
        #expect(why.words.contains("your backups were not changed"))
        #expect((why.details?.contains(item) ?? false) == hasDetails)
        #expect(!hasDetails || !why.words.contains(item))
        #expect(RestoreResult.complete.explanation == nil)
    }
}
