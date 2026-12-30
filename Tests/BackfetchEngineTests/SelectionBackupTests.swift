import BackfetchCore
import BackfetchTestSupport
import Foundation
import Testing

@testable import BackfetchEngine

/// The rule for what is backed up, with the real restic and a made-up home folder.
@Suite(.ownThreads)
struct SelectionBackupTests {
    private let test: BackupJobTests

    init() throws {
        test = try BackupJobTests()
        try test.setUp()
        try test.scratch.write("x", to: "source/Library/Mail/a")
    }

    /// As setup saves it: without sources.
    private func select(_ selection: Selection) throws {
        let old = try test.configuration()
        try test.save(
            Configuration(
                destination: old.destination, repositoryID: old.repositoryID, host: old.host,
                selection: selection))
    }

    private func newestFiles() throws -> Set<String> {
        let output = Lines()
        #expect(
            try test.scratch.restic().run(["ls", "latest", "--json"], onLine: output.add).code == 0)
        return Set(
            output.all.compactMap { SnapshotFile(line: $0)?.path.dropFirst(test.source.count + 1) }
                .map(String.init))
    }

    @Test func myFilesContainTheICloudFoldersButNotTheRestOfTheLibrary() throws {
        let saved = [
            "one.txt", "New folder/a", ".ssh/id",
            "Library/Mobile Documents/com~apple~CloudDocs/a",
            "Library/Mobile Documents/iCloud~md~obsidian/Documents/a",
        ]
        let leftOut = [
            ".cache/a", ".cargo/registry/a", "Library/Mail/a", "Library/Größe/a",
            "Library/Preferences/a", "Movies/a",
            "Library/Mobile Documents/com~apple~CloudDocs/.Trash/a",
        ]
        for file in saved + leftOut { try test.scratch.write("x", to: "source/\(file)") }

        var selection = Selection()
        try selection.leaveOut("\(test.source)/Movies", home: test.source)
        try select(selection)
        #expect(try test.job.run().lastAttempt?.outcome == .complete(vanished: []))
        #expect(try newestFiles() == Set(saved))

        // The rule is applied again at every start.
        try test.scratch.write("x", to: "source/Library/New/a")
        try test.scratch.write("x", to: "source/Another folder/a")
        #expect(try test.job.run().lastAttempt?.outcome == .complete(vanished: []))
        #expect(try newestFiles() == Set(saved + ["Another folder/a"]))
        // And only for this backup, not for good.
        #expect(try test.configuration().sources.isEmpty)
    }

    /// Without its names, all of the Library would be in the backup, or iCloud Drive missing from it.
    @Test func aLibraryThatCannotBeListedIsAFailure() throws {
        try select(Selection())
        let library = "\(test.source)/Library"
        #expect(chmod(library, 0) == 0)
        defer { chmod(library, 0o700) }
        guard case .failed(let reason, _) = try test.job.run().lastAttempt?.outcome else {
            Issue.record("expected a failure")
            return
        }
        #expect(reason.contains("cannot look into “\(library)”"))
        #expect(try test.scratch.dataFiles().isEmpty)
    }

    @Test func aLibraryThatDoesNotAnswerIsAFailure() throws {
        try select(Selection())
        let library = "\(test.source)/Library"
        let release = DispatchSemaphore(value: 0)
        defer { release.signal() }
        var job = test.job
        job.folderLimit = 0.2
        job.iCloud.openFolder = { path in
            if String(cString: path) == library { release.wait() }
            return FileSystem.real.openFolder(path)
        }
        #expect(
            try job.run().lastAttempt?.outcome
                == .failed(reason: UnansweredFolder(path: library).description))
    }
}
