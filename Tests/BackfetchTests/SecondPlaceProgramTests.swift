import BackfetchCore
import Foundation
import Testing

@testable import Backfetch
@testable import BackfetchEngine

/// The real program and its Terminal commands with two places for the backups.
struct SecondPlaceProgramTests {
    private let program: RealProgram
    private let second: Repository

    init() throws {
        program = try RealProgram()
        second = try program.addSecondPlace()
    }

    private func outcome(_ place: Place) throws -> Status.Outcome? {
        try program.backend(for: place).store.read(Status.self, from: FileName.status)?
            .lastAttempt?.outcome
    }

    private func isRunning(_ place: Place) throws -> Bool {
        try BackupLock.isHeld(in: program.backend(for: place).store)
    }

    private func waitForBoth() async throws {
        for place in Place.allCases { try await program.waitForJob(place) }
    }

    @Test func oneCommandBacksUpToBothAndRestoreSaysFromWhere() async throws {
        let output = try program.run("cli", "backup").output
        #expect(output.hasPrefix("First place: Backup disk\nThe backup starts now"))
        #expect(output.contains("\n\nSecond place: T7\nThe backup starts now"))
        try await waitForBoth()
        for place in Place.allCases {
            #expect(try outcome(place) == .complete(vanished: []))
        }
        let status = try program.run("cli", "status").output
        #expect(status.contains("First place: Backup disk\nBacked up\n"))
        #expect(status.contains("Second place: T7\nBacked up\n"))

        // One more only in the second place. launchd starts it like this.
        try program.write("newer, and longer", to: "one.txt")
        try await program.backend(for: .second).backUpNow()
        try await program.waitForJob(.second)
        #expect(try program.repository.snapshots().count == 1 && second.snapshots().count == 2)
        #expect(try program.run("cli", "snapshots").output.split(separator: "\n").count == 1)
        #expect(
            try program.run("cli", "snapshots", "--second").output.split(separator: "\n").count
                == 2)
        for (arguments, text) in [([], "one"), (["--second"], "newer, and longer")] {
            let into = "restored\(arguments.count)"
            let (process, output) = try program.start(
                ["cli", "restore", program.source.path, "--into", into] + arguments)
            process.waitUntilExit()
            let words = try String(contentsOf: output, encoding: .utf8)
            #expect(process.terminationStatus == 0, "\(words)")
            let file = program.folder.appending(path: into + program.source.path + "/one.txt")
            #expect(try String(contentsOf: file, encoding: .utf8) == text)
        }

        // If the first place is away, nothing is taken from the other one without a word.
        try FileManager.default.moveItem(
            at: program.folder.appending(path: "repo"),
            to: program.folder.appending(path: "away"))
        let away = try program.run("cli", "restore", program.source.path, "--into", "away 1")
        #expect(away.code != 0)
        #expect(
            !FileManager.default.fileExists(atPath: program.folder.appending(path: "away 1").path))
        #expect(try program.run("cli", "snapshots").code != 0)
    }

    @Test func eachJobStopsAlone() async throws {
        try program.createSlowFile()
        #expect(try program.run("cli", "backup").code == 0)
        try await program.wait { try isRunning(.first) && isRunning(.second) }
        try await program.backend(for: .second).stop()
        try await program.waitForJob(.second)
        #expect(try isRunning(.first) && !isRunning(.second))
        let stopped = Status.Outcome.failed(reason: "It was stopped before it was finished.")
        #expect(try outcome(.second) == stopped && outcome(.first) == nil)
        // The hourly repair of one does not end the backup of the other.
        try await program.backend(for: .second).repairBackgroundJob()
        #expect(try isRunning(.first))
        let output = try program.run("cli", "stop").output
        #expect(output.contains("First place: Backup disk\nThe backup is being stopped."))
        #expect(output.contains("Second place: T7\nNo backup is running."))
        try await program.waitForJob()
        #expect(try outcome(.first) == stopped)
    }

    @Test func aProblemWithOnePlaceDoesNotHideTheOther() async throws {
        let store = try program.backend(for: .second).store
        let intact = try Data(contentsOf: store.folder.appending(path: FileName.config))
        try Data("damaged".utf8).write(to: store.folder.appending(path: FileName.config))
        let backup = try program.run("cli", "backup")
        #expect(backup.code != 0 && backup.output.contains("The backup starts now"))
        #expect(backup.output.contains("The settings of your second backup place are damaged"))
        try await program.waitForJob()
        #expect(try outcome(.first) == .complete(vanished: []))
        let status = try program.run("cli", "status")
        #expect(status.code != 0 && status.output.contains("Backed up"))
        #expect(status.output.contains("Second place\nThe settings of your second backup place"))

        // The other way round, the first place is needed for both.
        try intact.write(to: store.folder.appending(path: FileName.config))
        try Data("damaged".utf8).write(
            to: program.store.folder.appending(path: FileName.config))
        let (process, output) = try program.start(["run", "second"])
        process.waitUntilExit()
        #expect(process.terminationStatus != 0)
        #expect(
            try String(contentsOf: output, encoding: .utf8).contains(
                DamagedSettings().description))
        #expect(try second.snapshots().isEmpty)
        // But not for restoring.
        #expect(try program.run("cli", "snapshots", "--second").code == 0)
        #expect(try program.run("cli", "snapshots").code != 0)
        // Its own damage is still mentioned.
        var record = Status()
        record.damage = "pack x"
        try store.write(record, to: FileName.status)
        #expect(
            try program.run("cli", "snapshots", "--second").output.contains(Status.damageWarning))
    }

    @Test func removedItIsNoLongerMentioned() async throws {
        _ = try program.run("cli", "backup")
        try await waitForBoth()
        try program.createSlowFile()
        _ = try program.run("cli", "backup")
        try await program.wait { try isRunning(.first) && isRunning(.second) }
        try await program.backend(for: .second).removeSecondPlace()
        #expect(try isRunning(.first) && !isRunning(.second))
        #expect(try second.snapshots().count == 1)
        #expect(try program.run("cli", "stop").output.hasPrefix("The backup is being stopped."))
        try await program.waitForJob()
        #expect(try !program.run("cli", "status").output.contains("place"))
        let absent = try program.run("cli", "snapshots", "--second")
        #expect(
            absent.code != 0 && absent.output.contains("There is no second place for the backups."))
    }

    @Test func killedAtAnyMomentNeitherHarmsTheOther() async throws {
        for round in 0..<5 {
            try program.write("round \(round)", to: "\(round).txt")
            let killed = round % 2 == 0 ? Place.second : .first
            #expect(try program.run("cli", "backup").code == 0)
            usleep(UInt32.random(in: 0..<2_000_000))
            program.killJob(killed)
            try await waitForBoth()
            #expect(try outcome(killed.other) == .complete(vanished: []))
        }
        #expect(try program.run("cli", "backup").code == 0)
        try await waitForBoth()
        for (place, repository) in zip(Place.allCases, [program.repository, second]) {
            #expect(try outcome(place) == .complete(vanished: []))
            #expect(try repository.output(["check", "--read-data"]).exit.code == 0)
            let newest = try #require(try repository.snapshots().max { $0.time < $1.time })
            #expect(
                try repository.files(in: newest.id, folder: program.source.path).count == 6)
        }
    }
}
