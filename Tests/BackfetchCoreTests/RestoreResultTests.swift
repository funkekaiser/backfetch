import Foundation
import Testing

@testable import BackfetchCore

struct RestoreResultTests {
    private let summary = #"{"message_type":"summary","total_files":1,"files_restored":1}"#

    @Test func isCompleteWhenNothingSpeaksAgainstIt() {
        #expect(
            RestoreResult(lines: [summary], exitCode: 0, target: "/new", absent: []) == .complete)
    }

    @Test func realOutputWithADamagedFile() throws {
        let url = try #require(
            Bundle.module.url(
                forResource: "restore-damaged", withExtension: "jsonl", subdirectory: "Fixtures"))
        let lines = try String(contentsOf: url, encoding: .utf8).split(separator: "\n")
        let result = RestoreResult(
            lines: lines.map(String.init), exitCode: 1, target: "/new", absent: [])
        guard case .incomplete(let missed, let reason) = result else {
            Issue.record("expected incomplete, got \(result)")
            return
        }
        #expect(missed.map(\.path) == ["/Users/example/big"])
        #expect(missed.first?.reason.contains("ciphertext verification failed") == true)
        #expect(reason?.details == "There were 2 errors")
    }

    @Test func aRequestedPathThatIsNotThereIsMissedEvenWithExitCode0() {
        #expect(
            RestoreResult(lines: [summary], exitCode: 0, target: "/new", absent: ["/a"])
                == .incomplete(
                    missed: [.init(path: "/a", reason: "It is not in this backup.", isOurs: true)],
                    reason: nil)
        )
    }

    /// Every one of these comes with exit code 0 or without a named file.
    @Test(
        arguments: [
            (#"{"message_type":"summary","files_restored":8,"files_skipped":1}"#, 0),
            (#"{"message_type":"summary","files_restored":8}"#, 1),
            ("", 0),
        ] as [(String, Int32)])
    func isNeverCompleteWithoutAReason(line: String, exitCode: Int32) {
        let result = RestoreResult(lines: [line], exitCode: exitCode, target: "/new", absent: [])
        guard case .incomplete([], .some) = result else {
            Issue.record("expected incomplete with a reason, got \(result)")
            return
        }
    }

    @Test func anErrorIsNeverCompleteEvenWithExitCode0() {
        let named = #"{"message_type":"error","error":{"message":"no"},"item":"/a"}"#
        let unnamed = #"{"message_type":"error","error":{"message":"no"}}"#
        #expect(
            RestoreResult(lines: [named, summary], exitCode: 0, target: "/new", absent: ["/a"])
                == .incomplete(missed: [.init(path: "/a", reason: "no")], reason: nil))
        #expect(
            RestoreResult(lines: [unnamed, summary], exitCode: 0, target: "/new", absent: [])
                == .incomplete(missed: [], reason: Explanation(restic: "no", exitCode: 0)))
    }

    /// The words of restic would look like damage, or like nothing that anybody knows.
    @Test func aLostDiskIsTheCauseWhateverResticSays() throws {
        let missed = [MissedItem(path: "/a", reason: "open data/1: no such file or directory")]
        let result = RestoreResult.incomplete(
            missed: missed, reason: Explanation(restic: "There were 2 errors", exitCode: 1)
        ).afterLosingTheDisk
        let explanation = try #require(result.explanation)
        #expect(explanation.words.contains("The backup disk was disconnected during the restore."))
        #expect(!explanation.words.contains("does not know why"))
        #expect(explanation.words.contains("damaged or cut off"))
        #expect(explanation.details?.contains("There were 2 errors") == true)
        #expect(explanation.details?.contains("no such file or directory") == true)
        #expect(RestoreResult.complete.afterLosingTheDisk == .complete)
    }

    /// Real output for a disk with exFAT, with shorter paths. To try it again, or with another backup, would never help.
    @Test(arguments: [false, true])
    func aDiskThatKnowsNoSecondNameIsNotTheFaultOfTheBackup(hasOtherError: Bool) throws {
        let link = """
            {"message_type":"error","error":{"message":"link /new/hard/one /new/hard/two: operation not supported"},\
            "during":"restore","item":"/hard/two"}
            """
        let other =
            #"{"message_type":"error","error":{"message":"read: no"},"during":"restore","item":"/a"}"#
        let end =
            #"{"message_type":"exit_error","code":1,"message":"Fatal: There were 1 errors"}"#
        let result = RestoreResult(
            lines: [link] + (hasOtherError ? [other] : []) + [summary, end], exitCode: 1,
            target: "/new", absent: [])
        guard case .incomplete(let missed, _) = result else {
            Issue.record("expected incomplete, got \(result)")
            return
        }
        #expect(missed.first?.path == "/hard/two")
        let words = try #require(result.explanation?.words)
        #expect(words.contains("several names") != hasOtherError)
        #expect(words.contains("damaged or cut off") == hasOtherError)
        #expect(words.contains("does not know why") == hasOtherError)
        #expect(result.explanation?.details?.contains("operation not supported") == true)
        // The lost disk comes first.
        let lost = try #require(result.afterLosingTheDisk.explanation?.words)
        #expect(lost.contains("was disconnected") && !lost.contains("several names"))
    }

    /// Files that were cut off or damaged look like the others.
    @Test func onlyACompleteRestoreGetsThePlainName() {
        let folder = URL(filePath: "/new/Restored", directoryHint: .isDirectory)
        #expect(RestoreResult.complete.location(for: folder) == folder)
        for result in [
            .incomplete(missed: [], reason: "x"),
            .incomplete(missed: [.init(path: "/a", reason: "no")], reason: nil),
        ] as [RestoreResult] {
            #expect(result.location(for: folder).path == "/new/Restored (incomplete)")
            #expect(result.location(for: folder) == RestoreResult.withGaps(folder))
        }
        #expect(RestoreResult.unfinished(folder).path == "/new/Restored (not finished)")
    }

    /// Real output after two names that differ only in case ended up in one file.
    @Test func namesTheOriginalPathOfAFileWithTheWrongContent() {
        let error =
            #"{"message_type":"error","error":{"message":"Unexpected content in /new/a/A, starting at offset 0"},"during":"restore","item":"/new/a/A"}"#
        let result = RestoreResult(
            lines: [summary, error], exitCode: 1, target: "/new", absent: [])
        guard case .incomplete(let missed, _) = result else {
            Issue.record("expected incomplete, got \(result)")
            return
        }
        #expect(missed.map(\.path) == ["/a/A"])
    }
}
