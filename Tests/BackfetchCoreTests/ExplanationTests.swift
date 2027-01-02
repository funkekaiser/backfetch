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
            (
                "Fatal: unable to open repository at sftp://me@127.0.0.1:1/a: unable to start the sftp session, "
                    + "error: error receiving version packet from server: server unexpectedly closed connection: "
                    + "unexpected EOF",
                .noSession
            ),
            ("user@example.org: Permission denied (publickey).", .sshKeyRefused),
            ("user@example.org: Permission denied (publickey,password).", .sshKeyRefused),
            ("Host key verification failed.", .otherServerKey),
            (
                "create repository at sftp://me@nas.local:22//a/mac failed: MkdirAll /a/mac/locks: permission denied",
                .folderRefused
            ),
            (
                "unable to create lock in backend: OpenFile /a/locks/4c-restic-temp-9c: permission denied",
                .folderRefused
            ),
            ("unable to open config file: Lstat /a/config: permission denied", .folderRefused),
            ("config cannot be loaded: Open /a/config: permission denied", .folderRefused),
            (
                "create repository at sftp://me@nas.local:22//volume1/mac failed: MkdirAll /volume1/mac/snapshots: "
                    + "sftp: \"Failure\" (SSH_FX_FAILURE)", .folderNotMade
            ),
            (
                "create repository at sftp://me@nas.local:22//a/x failed: MkdirAll /a/x/index: mkdir /a: not a directory",
                .folderNotMade
            ),
            (
                "Stat: The Access Key Id you provided does not exist in our records.",
                .loginRefused
            ),
            ("client.BucketExists: Access Denied.", .loginRefused),
            (
                "config or key 01820e5c is damaged: ciphertext verification failed", .damagedData
            ),
            ("LoadRaw(<index/1b91b01e3f>): invalid data returned", .damagedData),
            (
                "ReadFull(<data/ab>): open /a/data/ab/abababababababababababababababababababababababababababababababab: no such file or directory",
                .missingData
            ),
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
            "create repository at local:/a failed: mkdir /a: permission denied",
            // The disk of the server can be full.
            "OpenFile /a/data/00/b: sftp: \"Failure\" (SSH_FX_FAILURE)",
            "operation timed out", "Connection closed by 127.0.0.1 port 22", "killed", nil,
        ])
    func anUnknownCauseIsCalledUnknown(reason: String?) {
        let why = Explanation(restic: reason, exitCode: 137)
        #expect(why.words.contains("does not know why"))
        #expect(why.details == reason ?? "restic stopped with exit code 137")
        // A dying disk looks like this too, so nobody can promise that all is well.
        #expect(!why.words.contains(Explanation.noHarm))
        #expect(why.words.contains(Explanation.mayBeHarmed))
    }

    /// Then nobody can promise that all is well.
    private static func isAboutDamage(_ cause: KnownCause) -> Bool {
        cause == .damagedData || cause == .missingData
    }

    @Test func eachCauseSaysThatTheBackupsAreSafeAndWhatToDo() {
        for cause in KnownCause.allCases {
            #expect(cause.words.contains(Explanation.noHarm) == (!Self.isAboutDamage(cause)))
            #expect(
                ["Check ", "Ask ", "Free up ", "only backup location", "try an older one"].contains(
                    where: cause.words.contains), "\(cause)")
        }
    }

    /// Whoever has new access keys has to find out where they go.
    @Test func theMenuSaysWhereToEnterNewAccessKeys() {
        let brief = Explanation(KnownCause.loginRefused.words).brief
        // Also for whoever has mistyped them in setup, before there is anything in Settings.
        #expect(
            brief.hasSuffix(
                "Enter both keys again: if this location is set up already, click it in Settings, then “Edit Login…”."
            ))
    }

    /// Without the line, nobody can do what the message asks for.
    @Test func aRefusedKeySaysWhereToFindTheLine() {
        let way = "click it in Settings, then “Edit Login…” and “Copy SSH Key”"
        #expect(KnownCause.sshKeyRefused.words.contains(way))
        #expect(KnownCause.otherServerKey.words.contains("Settings, then “Edit Login…”"))
        let key = DefaultExclusion.all(home: "/h").first {
            $0.exclusion.rawValue.hasSuffix("id_backfetch")
        }
        #expect(key?.reason.contains("Settings, then “Edit Login…”") == true)
    }

    /// The first paragraph is for the menu and has all that is important.
    @Test func whatTheMenuSaysIsShort() {
        let full = [FullDisk.backupDisk, .mac]
        let texts =
            KnownCause.allCases.map(\.words) + full.map(\.explanation)
            + [
                Explanation(restic: nil, exitCode: 1).words, Status.damageWarning,
                Status.waitingForWiFi, Status.noTidyUpForWeeks,
                DamagedSettings().description,
            ]
            + full.flatMap { [$0.cleanUpExplanation, $0.unfinishedCleanUpExplanation] }
        for text in texts { #expect(Explanation(text).sentencesInBrief <= 3, "\(text)") }
        for cause in KnownCause.allCases where !Self.isAboutDamage(cause) {
            #expect(Explanation(cause.words).brief.contains(Explanation.noHarm))
        }
    }

    @Test func theRestIsNotLost() {
        let why = Explanation("A. B.\n\nC.\n\nD.", details: "e")
        #expect(why.brief == "A. B." && why.more == "C.\n\nD.\n\ne")
        #expect(Explanation("A.").brief == "A." && Explanation("A.").more == nil)
        #expect(Explanation("A.", details: "b").more == "b")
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
        // The disk was pulled out, or the file was removed. Only a disk without space is full.
        let gone = "open /Volumes/D/B/locks/1-tmp-2: no such file or directory"
        #expect(stopping(gone, "/Volumes/D/B", full, roomy) == .backupDisk)
        #expect(stopping(gone, "/Volumes/D/B", roomy, roomy) == nil)
        #expect(stopping(gone, "/Volumes/D/B", nil, roomy) == nil)
        #expect(stopping("ciphertext verification failed", "/Volumes/D/B", full, full) == nil)
    }

    @Test func aFullDiskNeverLeadsToDeletingBackupsByHand() {
        let words = FullDisk.backupDisk.cleanUpExplanation
        #expect(words.contains("still there") && words.contains("empty the Trash"))
        // They can be the only copy, so nobody should delete them in a hurry.
        #expect(words.contains("Move other files off this disk"))
        let ban = "never delete anything in the backup folder yourself"
        #expect(words.contains(ban))
        // Not only behind a button.
        #expect(Explanation(words).brief.contains(ban))
        #expect(Explanation(FullDisk.backupDisk.unfinishedCleanUpExplanation).brief.contains(ban))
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

        // The clean-up says what helps, and the other text would promise to make room.
        let full = FullDisk.backupDisk
        status.planTidyUp(
            now: now, problem: Explanation(full.unfinishedCleanUpExplanation), inDays: 1)
        status.record(.init(start: now, end: now, outcome: .failed(reason: full.explanation)))
        let words = status.summary(now: now)
        #expect(words.ranges(of: Status.sentence(full.unfinishedCleanUpExplanation)).count == 1)
        #expect(!words.contains("makes room if it can") && !words.contains("The next try"))

        status.planTidyUp(now: now, problem: Explanation("It is full."), inDays: 0)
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

    @Test func ourReasonsForMissedFilesAreShownAsTheyAre() throws {
        let time = Timestamp(seconds: 1_790_000_000, nanoseconds: 0)
        let large = ICloudFile(
            path: "/a",
            state: FileState(
                size: 50_000_000_000, modified: time, changed: time, isRegularFile: true,
                isICloudOnly: true, inode: 7))
        let plan = DownloadPlan(files: [large], freeSpace: 10_000_000_000)
        var finished = BackupReport(sources: ["/s"])
        finished.record(.summary(snapshotID: "abc"))
        guard case .incomplete(_, let absent) = finished.result(exitCode: 0) else {
            Issue.record("expected a missing source")
            return
        }
        let ours = plan.leftOut + [FragileFile.inUse("/b")] + absent
        #expect(ours.count == 3)
        for item in ours { #expect(item.explanation == item.reason && item.details == nil) }

        // Some of the others end with a full stop too.
        for words in [
            "read /c: input/output error", "Host key verification failed.", "Stat: Access Denied.",
        ] {
            let raw = MissedItem(path: "/c", reason: words)
            #expect(raw.explanation.contains("does not know why") && raw.details == words)
            #expect(raw.restoreExplanation == "It was not restored properly.")
        }
    }

    @Test func whoseReasonItIsIsSavedAndOldFilesStillLoad() throws {
        for item in [FragileFile.inUse("/b"), MissedItem(path: "/c", reason: "no")] {
            let data = try JSONEncoder().encode(item)
            #expect(try JSONDecoder().decode(MissedItem.self, from: data) == item)
        }
        let old = Data(#"{"path":"/c","reason":"no"}"#.utf8)
        #expect(
            try JSONDecoder().decode(MissedItem.self, from: old)
                == MissedItem(path: "/c", reason: "no"))
    }

    // MARK: - Restoring

    @Test(
        arguments: [
            (nil, "write /new/a: no space left on device", "not enough space", true),
            (
                "There were 2 errors", "ciphertext verification failed",
                "They may be damaged. Try the same with another backup.", true
            ),
            (
                "There were 2 errors", "read /a: input/output error",
                "does not know why. Try again.", true
            ),
            (
                "ssh: connect to host backup.example.com port 22: Operation timed out", "no",
                "cannot reach this backup location. Check that this Mac is online", true
            ),
            (
                "user@example.org: Permission denied (publickey).", "no",
                "does not accept the SSH key of Backfetch. Check", true
            ),
            ("Stat: Access Denied.", "no", "does not accept the access keys. Enter", true),
        ] as [(String?, String, String, Bool)])
    func anIncompleteRestoreSaysWhatToDo(
        reason: String?, item: String, advice: String, hasDetails: Bool
    ) throws {
        let result = RestoreResult.incomplete(
            missed: [.init(path: "/a", reason: item)],
            reason: reason.map { Explanation(restic: $0, exitCode: 1) })
        let why = try #require(result.explanation)
        #expect(why.words.contains(advice), "\(why.words)")
        #expect(why.words.contains("your backups were not changed"))
        #expect(why.words.contains("damaged or cut off, even if they look right"))
        #expect((why.details?.contains(item) ?? false) == hasDetails)
        #expect(item == "no" || !why.words.contains(item))
        #expect(reason.map(why.words.contains) != true)
        #expect(RestoreResult.complete.explanation == nil)
    }

    @Test func whatIsNotInTheBackupNeedsNoDetails() throws {
        let missing = MissedItem(path: "/a", reason: "It is not in this backup.", isOurs: true)
        let skipped = RestoreResult.incomplete(missed: [missing], reason: "1 file was left out.")
        for (result, advice) in [
            (.incomplete(missed: [missing], reason: nil), "Try the same with another backup."),
            (skipped, "1 file was left out. Restore what is missing on its own."),
        ] as [(RestoreResult, String)] {
            let why = try #require(result.explanation)
            #expect(why.words.hasSuffix(advice) && why.details == nil)
            #expect(!why.words.contains("damaged"))
        }
        #expect(missing.restoreExplanation == missing.reason)
    }
}

extension Explanation {
    fileprivate var sentencesInBrief: Int { brief.matches(of: /[.!?](?=\s|$)/).count }
}
