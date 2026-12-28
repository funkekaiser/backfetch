import Testing

@testable import BackfetchCore

struct BackupMessageTests {
    @Test(arguments: ["backup-complete", "backup-incomplete", "backup-source-vanished"])
    func understandsEveryLineOfRealOutput(fixture: String) throws {
        let unrecognized = try messages(fromFixture: fixture).filter {
            if case .unrecognized = $0 { true } else { false }
        }
        #expect(unrecognized.isEmpty)
    }

    @Test func readsProgressAndFillsInMissingCounters() {
        let line = """
            {"message_type":"status","percent_done":0.5,"total_files":2,"total_bytes":201000,\
            "bytes_done":1000,"current_files":["/a/new.bin"]}
            """
        #expect(
            BackupMessage(line: line)
                == .progress(
                    .init(
                        filesDone: 0, totalFiles: 2, bytesDone: 1000, totalBytes: 201_000,
                        currentFiles: ["/a/new.bin"])))
    }

    @Test(arguments: [
        ("new", BackupMessage.Change.new), ("modified", .modified), ("unchanged", .unchanged),
    ])
    func readsFinishedFiles(action: String, change: BackupMessage.Change) {
        let line = #"{"message_type":"verbose_status","action":"\#(action)","item":"/a/ü \"b\""}"#
        #expect(BackupMessage(line: line) == .finished(path: #"/a/ü "b""#, change: change))
    }

    @Test func treatsAnEmptySnapshotIDAsNone() {
        let line = """
            {"message_type":"summary","total_files_processed":1,"total_bytes_processed":2,\
            "data_added":3,"snapshot_id":""}
            """
        #expect(
            BackupMessage(line: line)
                == .summary(
                    .init(snapshotID: nil, filesProcessed: 1, bytesProcessed: 2, bytesAdded: 3)))
    }

    @Test func aDryRunHasNoSnapshot() {
        let line = """
            {"message_type":"summary","dry_run":true,"total_files_processed":1,\
            "total_bytes_processed":2,"data_added":3,"snapshot_id":"abc"}
            """
        #expect(
            BackupMessage(line: line)
                == .summary(
                    .init(snapshotID: nil, filesProcessed: 1, bytesProcessed: 2, bytesAdded: 3)))
    }

    @Test func tellsScanErrorsFromBackupErrors() {
        func line(_ during: String) -> String {
            #"{"message_type":"error","error":{"message":"no"},"during":"\#(during)","item":"/a"}"#
        }
        #expect(BackupMessage(line: line("scan")) == .scanError(path: "/a", reason: "no"))
        #expect(BackupMessage(line: line("archival")) == .itemError(path: "/a", reason: "no"))
    }

    @Test func anErrorItCannotReadIsStillAnError() {
        let line = #"{"message_type":"error","item":"/a"}"#
        #expect(BackupMessage(line: line) == .itemError(path: nil, reason: line))
    }

    @Test(arguments: [
        "", "Fatal: something in plain text", "error: something in plain text",
        "subprocess ssh: Authorized users only", "  indented", "{", "[]",
        #"{"message_type":"brand_new"}"#,
        #"{"message_type":"verbose_status","action":"brand_new","item":"/a"}"#,
    ])
    func keepsLinesItDoesNotUnderstand(line: String) {
        #expect(BackupMessage(line: line) == .unrecognized(line))
    }
}
