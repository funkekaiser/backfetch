import Testing

@testable import BackfetchCore

struct BackupResultTests {
    private let summary = BackupMessage.summary(
        .init(snapshotID: "abc", filesProcessed: 1, bytesProcessed: 1, bytesAdded: 1))

    private func result(
        _ messages: [BackupMessage], exitCode: Int32, sources: [String] = [],
        vanished: Set<String> = []
    ) -> BackupResult {
        var report = BackupReport(sources: sources)
        for message in messages { report.record(message) }
        return report.result(exitCode: exitCode, vanished: vanished)
    }

    @Test func realCompleteBackup() throws {
        let result = result(
            try messages(fromFixture: "backup-complete"), exitCode: 0,
            sources: ["/Users/example/Documents/Test/c2"])
        guard case .complete = result else {
            Issue.record("expected complete, got \(result)")
            return
        }
    }

    @Test func realBackupWithAnUnreadableFile() throws {
        let result = result(try messages(fromFixture: "backup-incomplete"), exitCode: 3)
        guard case .incomplete(_, let missed) = result else {
            Issue.record("expected incomplete, got \(result)")
            return
        }
        #expect(missed.map(\.path) == ["/Users/example/Documents/Test/c4/new.bin"])
    }

    /// Real output: restic exits with 0 and prints no error when a source vanishes while it runs.
    @Test func realBackupWhoseSourceVanishedIsNotComplete() throws {
        let result = result(
            try messages(fromFixture: "backup-source-vanished"), exitCode: 0,
            sources: ["/Users/example/a", "/Users/example/z/"])
        guard case .incomplete(_, let missed) = result else {
            Issue.record("expected incomplete, got \(result)")
            return
        }
        #expect(missed.map(\.path) == ["/Users/example/z"])
    }

    @Test func aScanErrorAloneIsHarmless() {
        let error = BackupMessage.scanError(path: "/a/tmp", reason: "gone")
        #expect(result([error, summary], exitCode: 0) == .complete(snapshotID: "abc"))
    }

    /// If it was renamed before the backup itself came to it, restic says nothing more and ends with 0.
    @Test func whatWasRefusedWhileCountingAndIsGoneLaterIsMissing() {
        let reason = "openfile for readdirnames failed: open /s/a: permission denied"
        let refused = BackupMessage.scanError(path: "/s/a", reason: reason)
        #expect(result([refused, summary], exitCode: 0) == .complete(snapshotID: "abc"))
        #expect(
            result([refused, refused, summary], exitCode: 0, vanished: ["/s/a"])
                == .incomplete(snapshotID: "abc", missed: [.init(path: "/s/a", reason: reason)]))
        #expect(
            result([refused, summary], exitCode: 0, sources: ["/s/a"], vanished: ["/s/a"])
                == .incomplete(snapshotID: "abc", missed: [.init(path: "/s/a", reason: reason)]))
        var report = BackupReport(sources: [])
        report.record(refused)
        #expect(report.pathsToCheck == ["/s/a"])
        let gone = BackupMessage.scanError(path: "/s/a", reason: absent("/s/a"))
        #expect(
            result([gone, summary], exitCode: 0, vanished: ["/s/a"]) == .complete(snapshotID: "abc")
        )
    }

    @Test func anErrorWithoutAPathIsNeverComplete() {
        let error = BackupMessage.itemError(path: nil, reason: "?")
        #expect(
            result([error, summary], exitCode: 0) == .incomplete(snapshotID: "abc", missed: []))
    }

    @Test func aMissingSourceThatResticNamedIsListedOnce() {
        let error = BackupMessage.itemError(path: "/a", reason: "no")
        #expect(
            result([error, summary], exitCode: 3, sources: ["/a"])
                == .incomplete(snapshotID: "abc", missed: [.init(path: "/a", reason: "no")]))
    }

    /// What restic says about a file that is no longer there when it wants to read it.
    private func absent(_ path: String) -> String { "open \(path): no such file or directory" }

    private func errors(_ paths: String...) -> [BackupMessage] {
        paths.map { .itemError(path: $0, reason: absent($0)) }
    }

    @Test func filesDeletedMeanwhileDoNotSpoilABackup() {
        #expect(
            result(errors("/s/a", "/s/b") + [summary], exitCode: 3, vanished: ["/s/a", "/s/b"])
                == .complete(snapshotID: "abc", vanished: ["/s/a", "/s/b"]))
    }

    /// Real reasons, with other paths.
    @Test(arguments: [
        "open /s/a: no such file or directory",
        "openfile for readdirnames failed: open /s/a: no such file or directory",
        "incomplete metadata for /s/a: xattr.list /s/a: no such file or directory",
    ])
    func everyWayToSayThatAFileIsAbsentIsUnderstood(reason: String) {
        #expect(
            result(
                [.itemError(path: "/s/a", reason: reason), summary], exitCode: 3,
                vanished: ["/s/a"])
                == .complete(snapshotID: "abc", vanished: ["/s/a"]))
    }

    /// It can have been moved after restic was refused, and be missing in the backup without having been deleted.
    /// The last reason is about a file in the repository.
    @Test(arguments: [
        "open /s/a: permission denied",
        "openfile for readdirnames failed: open /s/a: permission denied",
        "openfile for readdirnames failed: open /s/a: operation not permitted",
        "lstat /s/a: permission denied",
        "incomplete metadata for /s/a: xattr.list /s/a: permission denied",
        "failed to save /s/a: read /s/a: input/output error",
        "failed to save /s/a: read /s/a: resource deadlock avoided",
        "failed to save /s/a: read /s/a: operation timed out",
        "",
        "tree a450b9e4 could not be loaded; the repository could be damaged: ReadFull(<data/9b17d4ae4a>): "
            + "open /repo/data/9b/9b17d4ae: no such file or directory",
    ])
    func whatCouldNotBeReadIsNotExcusedIfItIsGoneLater(reason: String) {
        let refused = BackupMessage.itemError(path: "/s/a", reason: reason)
        #expect(
            result([refused, summary], exitCode: 3, vanished: ["/s/a"])
                == .incomplete(snapshotID: "abc", missed: [.init(path: "/s/a", reason: reason)]))
        #expect(
            result(errors("/s/b") + [refused, summary], exitCode: 3, vanished: ["/s/a", "/s/b"])
                == .incomplete(snapshotID: "abc", missed: [.init(path: "/s/a", reason: reason)]))
    }

    /// Whichever comes first, also if it was refused when restic only counted files.
    @Test func oneOtherErrorIsEnoughToExcuseNothing() {
        let reason = "open /s/a: permission denied"
        let others: [BackupMessage] = [
            .itemError(path: "/s/a", reason: reason), .scanError(path: "/s/a", reason: reason),
        ]
        for other in others {
            for messages in [errors("/s/a") + [other], [other] + errors("/s/a")] {
                let result = result(messages + [summary], exitCode: 3, vanished: ["/s/a"])
                guard case .incomplete(_, let missed) = result else {
                    Issue.record("expected incomplete, got \(result)")
                    continue
                }
                #expect(missed.map(\.path) == ["/s/a"])
            }
        }
        let gone = BackupMessage.scanError(path: "/s/a", reason: absent("/s/a"))
        #expect(
            result([gone] + errors("/s/a") + [summary], exitCode: 3, vanished: ["/s/a"])
                == .complete(snapshotID: "abc", vanished: ["/s/a"]))
    }

    @Test func oneFileThatStillExistsMakesItIncomplete() {
        #expect(
            result(errors("/s/a", "/s/b") + [summary], exitCode: 3, vanished: ["/s/a"])
                == .incomplete(
                    snapshotID: "abc", missed: [.init(path: "/s/b", reason: absent("/s/b"))]))
    }

    @Test func nothingIsExcusedWhenTheSourceItselfIsGone() {
        let seen = BackupMessage.finished(path: "/s/", change: .new)
        #expect(
            result(
                errors("/s/a") + [seen, summary], exitCode: 3, sources: ["/s"],
                vanished: ["/s", "/s/a"])
                == .incomplete(
                    snapshotID: "abc", missed: [.init(path: "/s/a", reason: absent("/s/a"))]))
    }

    @Test func aVanishedFileDoesNotExcuseAnErrorWithoutAPath() {
        let unnamed = BackupMessage.itemError(path: nil, reason: "?")
        #expect(
            result(errors("/s/a") + [unnamed, summary], exitCode: 3, vanished: ["/s/a"])
                == .incomplete(snapshotID: "abc", missed: []))
    }

    @Test func nothingIsExcusedIfResticSaidSomethingWeDoNotUnderstand() {
        let unknown = BackupMessage.unrecognized("error: could not read /s/important")
        #expect(
            result(errors("/s/a") + [unknown, summary], exitCode: 3, vanished: ["/s/a"])
                == .incomplete(
                    snapshotID: "abc", missed: [.init(path: "/s/a", reason: absent("/s/a"))]))
    }

    /// The same with the lines as restic writes them.
    @Test(arguments: ["error: could not read /s/important", "Fatal: no", "{"])
    func aLineThatIsNotJSONExcusesNothing(line: String) {
        let lines = [
            """
            {"message_type":"error","error":{"message":"\(absent("/s/a"))"},"during":"archival","item":"/s/a"}
            """,
            line,
            """
            {"message_type":"summary","total_files_processed":1,"total_bytes_processed":1,\
            "data_added":1,"snapshot_id":"abc"}
            """,
        ]
        var report = BackupReport(sources: [])
        for line in lines { report.record(BackupMessage(line: line)) }
        #expect(
            report.result(exitCode: 3, vanished: ["/s/a"])
                == .incomplete(
                    snapshotID: "abc", missed: [.init(path: "/s/a", reason: absent("/s/a"))]))
    }

    @Test func exitCode3IsNeverCompleteEvenWithoutANamedFile() {
        #expect(result([summary], exitCode: 3) == .incomplete(snapshotID: "abc", missed: []))
    }

    @Test func anErrorIsNeverCompleteEvenWithExitCode0() {
        let error = BackupMessage.itemError(path: "/a", reason: "no")
        #expect(
            result([error, summary], exitCode: 0)
                == .incomplete(snapshotID: "abc", missed: [.init(path: "/a", reason: "no")]))
    }

    @Test func listsAFileOnceWhenResticReportsItTwice() {
        let error = BackupMessage.itemError(path: "/a", reason: "no")
        #expect(
            result([error, error, summary], exitCode: 3)
                == .incomplete(snapshotID: "abc", missed: [.init(path: "/a", reason: "no")]))
    }

    @Test(arguments: [0, 3] as [Int32])
    func withoutASnapshotItFailed(exitCode: Int32) {
        let why = Explanation(restic: nil, exitCode: exitCode)
        #expect(why.details == "restic stopped with exit code \(exitCode)")
        #expect(
            result([], exitCode: exitCode) == .failed(reason: why.words, details: why.details))
    }

    @Test(arguments: [1, 10, 11, 12, 130, 137] as [Int32])
    func otherExitCodesFailEvenWithASnapshot(exitCode: Int32) {
        let exit = BackupMessage.exitError(code: exitCode, message: "why")
        // After an interruption, restic only says that it was one.
        let why = Explanation(restic: exitCode == 130 ? nil : "why", exitCode: exitCode)
        #expect(
            result([summary, exit], exitCode: exitCode)
                == .failed(reason: why.words, details: why.details))
    }

    /// How a backup failed whose output had these lines.
    private func failure(_ lines: [String]) -> BackupResult {
        result(lines.map(BackupMessage.init), exitCode: 1)
    }

    private func exitError(_ message: String) -> String {
        #"{"message_type":"exit_error","code":1,"message":"Fatal: \#(message)"}"#
    }

    /// restic's last words are the same whatever is wrong with the connection.
    @Test(arguments: [
        ("user@example.org: Permission denied (publickey).", KnownCause.sshKeyRefused),
        ("Host key verification failed.", .otherServerKey),
        ("ssh: connect to host example.org port 22: Connection refused", .noConnection),
    ])
    func theOutputOfSSHSaysWhyABackupFailed(output: String, cause: KnownCause) {
        let last = "unable to save snapshot: ssh command exited: exit status 255"
        #expect(
            failure(
                ["subprocess ssh: Authorized users only", "subprocess ssh: " + output]
                    + [exitError(last)]) == .failed(reason: cause.words, details: output))
        // If nobody knows the cause, it is what restic says.
        #expect(
            failure([exitError(last)])
                == .failed(reason: Explanation(restic: last, exitCode: 1).words, details: last))
    }

    /// This decides whether room is made. Whatever else there is, it must be found.
    @Test(arguments: [
        "write /repo/data/a0/a01b: no space left on device",
        "open /repo/data/a0/a01b-tmp-12: no such file or directory",
    ])
    func noSpaceIsFoundWhereverResticSaysIt(cause: String) {
        let greeting = "subprocess ssh: Authorized users only"
        let outputs = [
            [exitError(cause)], [greeting, exitError("unable to save snapshot: " + cause)],
            [greeting, exitError(#"unable to save snapshot\n"# + cause + #"\nmore"#)],
            [greeting, exitError(#"ssh command exited\n"# + cause)],
            [exitError(cause), greeting, "plain text"], ["Fatal: " + cause, "plain text"],
        ]
        for output in outputs {
            guard case .failed(let reason, let details?) = failure(output) else {
                Issue.record("expected a failure with details")
                continue
            }
            #expect(details.hasSuffix(cause) && reason == KnownCause.noSpace.words)
            let space = FullDisk.Space(free: 500, size: 1000)
            #expect(FullDisk(reason: details, backupDisk: space, mac: nil) == .backupDisk)
        }
    }

    /// Real output for a source that is not there at the start, for a server with a greeting, and for one
    /// that is slow to answer, and after our own stop.
    @Test func outputThatIsNotAboutAFileDoesNotSpoilABackup() {
        let harmless = [
            "/s does not exist, skipping", "subprocess ssh: Authorized users only",
            "Save(<data/09121f3828>) returned error, retrying after 1.2s: timeout",
            "\rsignal interrupt received, cleaning up ",
        ]
        let seen = BackupMessage.finished(path: "/s", change: .new)
        #expect(
            result(
                errors("/s/a") + harmless.map { .unrecognized($0) } + [seen, summary], exitCode: 3,
                sources: ["/s"], vanished: ["/s/a"])
                == .complete(snapshotID: "abc", vanished: ["/s/a"]))
    }

    @Test func theMostCommonReasonsSayWhatToDo() {
        func explanation(_ reason: String) -> String {
            MissedItem(path: "/a", reason: reason).explanation
        }
        // From restic and from our scan.
        for reason in ["open /a: operation not permitted", "Operation not permitted"] {
            #expect(explanation(reason).contains("System Settings under Privacy & Security"))
        }
        #expect(explanation("open /a: permission denied").contains("Get Info"))
        #expect(explanation("read /a: input/output error").contains("does not know why"))
    }
}
