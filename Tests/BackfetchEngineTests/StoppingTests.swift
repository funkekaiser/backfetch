import BackfetchCore
import BackfetchTestSupport
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

/// A folder that never answers, like one about which macOS asks the user.
private final class SilentFolder: Sendable {
    private let end = DispatchSemaphore(value: 0)
    let system: FileSystem

    init(_ silent: String) {
        var system = FileSystem.standIn
        system.openFolder = { [end] path in
            if silent == String(cString: path) {
                end.wait()
                end.signal()
            }
            return FileSystem.real.openFolder(path)
        }
        self.system = system
    }

    /// Lets the threads go that it has held up.
    func answer() { end.signal() }
}

/// Nothing may hold up a backup for ever, and a stop has to work at any time: macOS kills the job after a
/// minute, and then nobody would know what came of the backup.
extension BackupJobTests {
    private func seconds(_ body: () throws -> Void) rethrows -> TimeInterval {
        let start = Date.now
        try body()
        return Date.now.timeIntervalSince(start)
    }

    // MARK: - Folders that do not answer

    @Test func onlyAFolderThatDoesNotAnswerIsAProblem() throws {
        let silent = scratch.path(of: "silent")
        let folder = SilentFolder(silent)
        defer { folder.answer() }
        let questions = FolderQuestions(home: scratch.url.path, system: folder.system, limit: 1)
        #expect(throws: UnansweredFolder(path: silent)) {
            try questions.check(silent, shouldStop: { nil })
        }
        // An error is an answer too.
        let locked = scratch.path(of: "locked")
        try #require(mkdir(locked, 0) == 0)
        // Otherwise the scratch folder cannot be removed.
        defer { chmod(locked, 0o700) }
        for path in [source, locked, scratch.path(of: "gone")] {
            try questions.check(path, shouldStop: { nil })
        }
    }

    /// The question can also be about a folder deep inside an allowed one.
    @Test(arguments: ["source", "source/a/silent"])
    func aFolderThatDoesNotAnswerMakesTheBackupFail(name: String) throws {
        let repository = try setUp()
        try scratch.write("text", to: "source/a/silent/file.txt")
        let path = scratch.path(of: name)
        let folder = SilentFolder(path)
        defer { folder.answer() }
        var job = job
        job.iCloud = folder.system
        job.folderLimit = 1
        #expect(
            try job.run().lastAttempt?.outcome
                == .failed(reason: UnansweredFolder(path: path).description))
        #expect(try repository.snapshots().isEmpty)
    }

    /// With the usual limit of a minute.
    @Test(arguments: ["source", "source/a/silent"])
    func aStopDoesNotWaitForAFolder(path: String) throws {
        try setUp()
        try scratch.write("text", to: "source/a/silent/file.txt")
        let folder = SilentFolder(scratch.path(of: path))
        defer { folder.answer() }
        var job = job
        job.iCloud = folder.system
        let store = store
        let duration = try seconds {
            let status = try job.run(shouldStop: {
                // Not before it looks at the folders.
                let progress = try? store.read(BackupProgress.self, from: FileName.progress)
                return progress == nil ? nil : "You stopped it."
            })
            #expect(status.lastAttempt?.outcome == .stopped)
        }
        #expect(duration < 30)
    }

    /// A large folder may take longer than the limit, as long as something moves.
    @Test func aSlowFolderIsNotASilentOne() throws {
        for number in 0..<6 { try scratch.write("text", to: "slow/\(number)") }
        try scratch.createICloudOnlyFile("slow/cloud")
        var system = FileSystem.standIn
        system.nextEntry = {
            usleep(300_000)
            errno = 0
            return FileSystem.real.nextEntry($0)
        }
        let scan = try ICloudScan(
            sources: [scratch.path(of: "slow")], exclusions: [], system: system, limit: 1)
        #expect(scan.files.count == 1 && scan.unreadable.isEmpty)
    }

    /// One scan can remember many files, and a program can make many scans.
    @Test func aScanDoesNotStayInMemory() throws {
        final class Token: Sendable {}
        weak var left: Token?
        do {
            let token = Token()
            left = token
            var system = FileSystem.standIn
            system.nextEntry = { [token] stream in
                withExtendedLifetime(token) { FileSystem.real.nextEntry(stream) }
            }
            _ = try scratch.scan(["source"], system: system)
        }
        // The thread may need a moment to end.
        for _ in 0..<50 where left != nil { usleep(100_000) }
        #expect(left == nil)
    }

    /// Otherwise it would go on for a long time next to the following backup.
    @Test func aStoppedScanEnds() throws {
        for number in 0..<100 { try scratch.write("text", to: "many/\(number)") }
        let entries = Mutex(0)
        var system = FileSystem.standIn
        system.nextEntry = {
            entries.withLock { $0 += 1 }
            usleep(100_000)
            return FileSystem.real.nextEntry($0)
        }
        #expect(throws: RepositoryError.restic(.stopped, reason: "stop")) {
            try ICloudScan(
                sources: [scratch.path(of: "many")], exclusions: [], system: system,
                shouldStop: { "stop" })
        }
        usleep(300_000)
        let count = entries.withLock { $0 }
        usleep(500_000)
        #expect(entries.withLock { $0 } == count && count < 100)
    }

    // MARK: - Commands that do not answer

    /// The commands of a backup, in this order. Each hangs in turn, like one whose server is gone.
    @Test(
        arguments: [
            ("cat", 1), ("unlock", 1), ("snapshots", 1), ("rewrite", 1), ("snapshots", 2),
            ("backup", 1), ("forget", 1), ("snapshots", 3), ("tag", 1), ("snapshots", 4),
        ])
    func aStopEndsEveryCommand(command: String, call: Int) throws {
        try setUp()
        _ = try job.run()
        // For `rewrite` and `forget`.
        #expect(chmod(scratch.path(of: "source/one.txt"), 0o600) == 0)

        let marker = scratch.path(of: "waiting")
        var job = job
        job.stopGrace = 1
        job.installation.restic = try scratch.wrappedRestic(
            """
            if [ $command = \(command) ] \\
              && [ $(grep -cx \(command) '\(scratch.path(of: "calls"))') = \(call) ]; then
              trap 'exit 130' INT
              touch '\(marker)'
              while :; do sleep 0.1; done
            fi
            """)
        var outcome: Status.Outcome?
        let duration = try seconds {
            outcome = try job.run(shouldStop: {
                FileManager.default.fileExists(atPath: marker) ? "You stopped it." : nil
            }).lastAttempt?.outcome
        }
        #expect(FileManager.default.fileExists(atPath: marker))
        #expect(duration < 40)
        // Before the snapshot is confirmed, nobody knows whether it can be used. The label is not needed.
        let isConfirmed = command == "tag" || (command, call) == ("snapshots", 4)
        #expect(
            outcome == (isConfirmed ? .complete(vanished: []) : .stopped))
    }

    /// The last short steps get the time that they usually need.
    @Test func aStopRightAfterResticHasFinishedDoesNotMakeAGoodBackupFail() throws {
        let repository = try setUp()
        let marker = scratch.path(of: "finished")
        var job = job
        job.installation.restic = try scratch.wrappedRestic(
            """
            if [ $command = snapshots ] && grep -qx backup '\(scratch.path(of: "calls"))'; then
              touch '\(marker)'
              sleep 2
            fi
            """)
        let status = try job.run(shouldStop: {
            FileManager.default.fileExists(atPath: marker) ? "You stopped it." : nil
        })
        #expect(status.lastAttempt?.outcome == .complete(vanished: []))
        #expect(status.isTidyUpDue(now: .now))
        #expect(try repository.snapshots().map(\.isComplete) == [true])
    }

    /// The marker is there once restic has done this much. It then waits for the stop and ends with this code.
    private func resticThatIsStopped(
        after script: String, code: Int
    ) throws -> (program: URL, marker: String) {
        let marker = scratch.path(of: "waiting")
        let program = try scratch.wrappedRestic(
            """
            if [ $command = backup ]; then
              \(script)
              trap 'printf "\\rsignal interrupt received, cleaning up \\n" >&2; exit \(code)' INT
              touch '\(marker)'
              while :; do sleep 0.1; done
            fi
            """)
        return (program, marker)
    }

    /// The snapshot is saved then. restic ends with 130 if the stop comes while it removes its lock, otherwise with
    /// the code that it would have had anyway.
    @Test(arguments: [0, 130, 3])
    func aStopWhileResticEndsDoesNotMakeAGoodBackupFail(code: Int) throws {
        let repository = try setUp()
        if code == 3 {
            try scratch.write("secret", to: "source/locked.txt")
            #expect(chmod(scratch.path(of: "source/locked.txt"), 0) == 0)
        }
        var job = job
        let marker: String
        (job.installation.restic, marker) = try resticThatIsStopped(
            after: "'\(scratch.restic().executable.path)' \"$@\"", code: code)
        let outcome = try job.run(shouldStop: {
            FileManager.default.fileExists(atPath: marker) ? "You stopped it." : nil
        }).lastAttempt?.outcome
        if code == 3 {
            guard case .incomplete(let missed) = outcome else {
                Issue.record("expected incomplete, got \(String(describing: outcome))")
                return
            }
            #expect(missed.map(\.path) == [scratch.path(of: "source/locked.txt")])
        } else {
            #expect(outcome == .complete(vanished: []))
        }
        #expect(
            try repository.snapshots().map(\.tags)
                == [["backfetch", code == 3 ? "incomplete" : "complete"]])
    }

    /// What restic says about a stop is not about a file. After anything else that we do not understand, nobody
    /// knows whether restic would have ended with 3.
    @Test(arguments: [false, true])
    func onlyAnUnknownLineMakesAStoppedBackupIncomplete(isUnknown: Bool) throws {
        let repository = try setUp()
        let gone = scratch.path(of: "source/gone.txt")
        let line =
            isUnknown
            ? "error: could not read something"
            : #"{"message_type":"error","error":{"message":"open \#(gone): no such file or directory"},"#
                + #""during":"archival","item":"\#(gone)"}"#
        var job = job
        let marker: String
        (job.installation.restic, marker) = try resticThatIsStopped(
            after: "echo '\(line)' >&2; '\(scratch.restic().executable.path)' \"$@\"", code: 130)
        let outcome = try job.run(shouldStop: {
            FileManager.default.fileExists(atPath: marker) ? "You stopped it." : nil
        }).lastAttempt?.outcome
        #expect(outcome == (isUnknown ? .incomplete(missed: []) : .complete(vanished: [gone])))
        #expect(
            try repository.snapshots().map(\.tags)
                == [["backfetch", isUnknown ? "incomplete" : "complete"]])
    }

    /// Otherwise older backups could be removed for one that did fit.
    @Test func aDiskThatIsFullOnceResticHasFinishedDoesNotMakeAGoodBackupFail() throws {
        let repository = try setUp()
        var job = job
        let marker: String
        (job.installation.restic, marker) = try resticThatIsStopped(
            after: "'\(scratch.restic().executable.path)' \"$@\"", code: 130)
        job.diskSpace = { _ in
            let isFull = FileManager.default.fileExists(atPath: marker)
            return .init(free: isFull ? 0 : 100_000_000_000, size: 200_000_000_000)
        }
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
        #expect(try repository.snapshots().map(\.tags) == [["backfetch", "complete"]])
    }

    /// Whatever code restic ends with, there is no backup without a snapshot.
    @Test(arguments: [0, 130, 3])
    func aStopBeforeResticHasFinishedIsAlwaysAFailure(code: Int) throws {
        let repository = try setUp()
        var job = job
        let marker: String
        (job.installation.restic, marker) = try resticThatIsStopped(after: "", code: code)
        let outcome = try job.run(shouldStop: {
            FileManager.default.fileExists(atPath: marker) ? "You stopped it." : nil
        }).lastAttempt?.outcome
        #expect(outcome == .stopped)
        #expect(try repository.snapshots().isEmpty)
    }

    @Test func aStopDoesNotWaitForEvictions() throws {
        let paths = (0..<20).map { "file \($0)" }
        for path in paths { try scratch.createICloudOnlyFile(path) }
        let end = DispatchSemaphore(value: 0)
        let eviction = Eviction.standIn { _ in
            end.wait()
            end.signal()
        }
        let queue = EvictionQueue(
            scan: try scratch.scan(), eviction: eviction, shouldStop: { "stop" })
        let duration = seconds {
            for path in paths { queue.add(scratch.path(of: path)) }
            queue.finish()
        }
        #expect(duration < 10)
        end.signal()
    }
}
