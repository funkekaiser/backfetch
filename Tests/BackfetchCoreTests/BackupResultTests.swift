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

    private func errors(_ paths: String...) -> [BackupMessage] {
        paths.map { .itemError(path: $0, reason: "no") }
    }

    @Test func filesDeletedMeanwhileDoNotSpoilABackup() {
        #expect(
            result(errors("/s/a", "/s/b") + [summary], exitCode: 3, vanished: ["/s/a", "/s/b"])
                == .complete(snapshotID: "abc", vanished: ["/s/a", "/s/b"]))
    }

    @Test func oneFileThatStillExistsMakesItIncomplete() {
        #expect(
            result(errors("/s/a", "/s/b") + [summary], exitCode: 3, vanished: ["/s/a"])
                == .incomplete(snapshotID: "abc", missed: [.init(path: "/s/b", reason: "no")]))
    }

    @Test func nothingIsExcusedWhenTheSourceItselfIsGone() {
        let seen = BackupMessage.finished(path: "/s/", change: .new)
        #expect(
            result(
                errors("/s/a") + [seen, summary], exitCode: 3, sources: ["/s"],
                vanished: ["/s", "/s/a"])
                == .incomplete(snapshotID: "abc", missed: [.init(path: "/s/a", reason: "no")]))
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
                == .incomplete(snapshotID: "abc", missed: [.init(path: "/s/a", reason: "no")]))
    }

    /// The same with the lines as restic writes them.
    @Test(arguments: ["error: could not read /s/important", "Fatal: no", "{"])
    func aLineThatIsNotJSONIsKeptAndExcusesNothing(line: String) {
        let lines = [
            #"{"message_type":"error","error":{"message":"no"},"during":"archival","item":"/s/a"}"#,
            line,
            """
            {"message_type":"summary","total_files_processed":1,"total_bytes_processed":1,\
            "data_added":1,"snapshot_id":"abc"}
            """,
        ]
        var report = BackupReport(sources: [])
        for line in lines { report.record(BackupMessage(line: line)) }
        #expect(report.unrecognized == [line])
        #expect(
            report.result(exitCode: 3, vanished: ["/s/a"])
                == .incomplete(snapshotID: "abc", missed: [.init(path: "/s/a", reason: "no")]))
    }

    @Test func keepsUnrecognizedLinesButNotWithoutLimit() {
        var report = BackupReport(sources: [])
        for number in 0..<1000 { report.record(.unrecognized("line \(number)")) }
        #expect(report.unrecognized.first == "line 0")
        #expect(report.unrecognized.count == 50)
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
        #expect(
            result([], exitCode: exitCode)
                == .failed(reason: "restic stopped with exit code \(exitCode)"))
    }

    @Test(arguments: [1, 10, 11, 12, 130, 137] as [Int32])
    func otherExitCodesFailEvenWithASnapshot(exitCode: Int32) {
        let exit = BackupMessage.exitError(code: exitCode, message: "why")
        #expect(result([summary, exit], exitCode: exitCode) == .failed(reason: "why"))
    }
    // MARK: - Whether every gap is named

    private func namesEveryGap(_ messages: [BackupMessage], exitCode: Int32 = 3) -> Bool {
        var report = BackupReport(sources: ["/s", "/disk"])
        for message in messages { report.record(message) }
        return report.namesEveryGap(exitCode: exitCode)
    }

    @Test func aGapWithoutANameIsNoticed() {
        #expect(namesEveryGap(errors("/s/a")))
        #expect(namesEveryGap([], exitCode: 0))
        #expect(!namesEveryGap([]))
        #expect(!namesEveryGap(errors("/s/a") + [.itemError(path: nil, reason: "?")]))
        #expect(!namesEveryGap(errors("/s/a") + [.unrecognized("error: could not read /s/b")]))
        // Also if there was no room for the line in the list.
        let greeting = BackupMessage.unrecognized("subprocess ssh: Authorized users only")
        #expect(
            !namesEveryGap(
                errors("/s/a") + Array(repeating: greeting, count: 60) + [.unrecognized("?")]))
    }

    /// Such a backup must not be replaced by one without the file.
    @Test func anUnchangedFileThatCannotBeOpenedHasACopy() {
        let reason = "incomplete metadata for /s/a: xattr.list /s/a: permission denied"
        let result = result([.itemError(path: "/s/a", reason: reason), summary], exitCode: 3)
        #expect(
            result
                == .incomplete(
                    snapshotID: "abc",
                    missed: [.init(path: "/s/a", reason: reason, hasDoubtfulCopy: true)]))
    }

    /// Real output for a source that is not there at the start, for a server with a greeting, and for one
    /// that is slow to answer.
    @Test func outputThatIsNotAboutAnotherFileHidesNoGap() {
        #expect(namesEveryGap([.unrecognized("/disk does not exist, skipping")]))
        #expect(!namesEveryGap([.unrecognized("/other does not exist, skipping")]))
        let harmless = [
            "subprocess ssh: Authorized users only",
            "Save(<data/09121f3828>) returned error, retrying after 1.2s: timeout",
        ]
        #expect(namesEveryGap(errors("/s/a") + harmless.map { .unrecognized($0) }))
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
        #expect(explanation("read /a: input/output error") == "read /a: input/output error")
    }
}
