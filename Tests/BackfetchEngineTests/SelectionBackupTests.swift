import BackfetchCore
import Foundation
import Testing

@testable import BackfetchEngine

/// The rule for what is backed up, with the real restic and a made-up home folder.
struct SelectionBackupTests {
    @Test func myFilesContainTheICloudFoldersButNotTheRestOfTheLibrary() throws {
        let test = try BackupJobTests()
        try test.setUp()
        let saved = [
            "one.txt", "New folder/a", ".ssh/id",
            "Library/Mobile Documents/com~apple~CloudDocs/a",
            "Library/Mobile Documents/iCloud~md~obsidian/Documents/a",
        ]
        let leftOut = [
            ".cache/a", ".cargo/registry/a", "Library/Mail/a", "Library/Preferences/a", "Movies/a",
            "Library/Mobile Documents/com~apple~CloudDocs/.Trash/a",
        ]
        for file in saved + leftOut { try test.scratch.write("x", to: "source/\(file)") }

        let old = try test.configuration()
        var selection = Selection()
        try selection.leaveOut("\(test.source)/Movies", home: test.source)
        let configuration = Configuration(
            destination: old.destination, repositoryID: old.repositoryID, host: old.host,
            selection: selection)
        try test.save(configuration)
        guard case .failed = try test.job.run().lastAttempt?.outcome else {
            Issue.record("a selection that was not applied must never look like a backup")
            return
        }

        let library = try FileManager.default.contentsOfDirectory(
            atPath: "\(test.source)/Library")
        try test.save(configuration.applyingSelection(home: test.source, library: library))
        #expect(try test.job.run().lastAttempt?.outcome == .complete(vanished: []))

        let output = Lines()
        #expect(
            try test.scratch.restic().run(["ls", "latest", "--json"], onLine: output.add).code == 0)
        let files = output.all.compactMap { SnapshotFile(line: $0)?.path }
        #expect(Set(files) == Set(saved.map { "\(test.source)/\($0)" }))
    }
}
