import BackfetchCore
import BackfetchTestSupport
import Foundation
import Testing

@testable import Backfetch
@testable import BackfetchEngine

/// The real program and its Terminal commands with three destinations.
struct SeveralDestinationsProgramTests {
    private let program: RealProgram
    private let repositories: [Repository]
    private let names = ["Backup disk", "T7", "T8"]
    private let complete = Status.Outcome.complete(vanished: [])

    init() throws {
        program = try RealProgram()
        repositories = [
            program.repository, try program.addDestination(named: "T7"),
            try program.addDestination(named: "T8"),
        ]
    }

    private func outcome(_ index: Int) throws -> Status.Outcome? {
        try program.status(index)?.lastAttempt?.outcome
    }

    private func phase(_ index: Int) throws -> BackupProgress.Phase? {
        guard try program.isBackupRunning(index) else { return nil }
        return try? program.store(index).read(BackupProgress.self, from: FileName.progress)?.phase
    }

    private func waitForAll() async throws {
        for index in names.indices { try await program.waitForJob(index) }
    }

    /// The destination whose backup runs, while the two others wait for their turn.
    private func startAllWithASlowBackup() async throws -> Int {
        try program.createSlowFile()
        #expect(try program.run("cli", "backup").code == 0)
        var running: Int?
        try await program.wait {
            let phases = try names.indices.map(phase)
            running = phases.firstIndex(of: .backingUp)
            return running != nil && phases.count { $0 == .waiting } == 2
        }
        return try #require(running)
    }

    /// A name could otherwise hide or invent lines in Terminal. Servers write some of the details.
    @Test func namesCannotChangeWhatTerminalShows() throws {
        try program.addDestination(named: "T9\u{1B}[2K", in: "T9")
        var status = Status()
        let missed = MissedItem(path: "/a\nBacked up\u{1B}[1A", reason: "no\u{9B}2K")
        let now = Date.now
        status.record(.init(start: now, end: now, outcome: .incomplete(missed: [missed])))
        status.damage = "pack\u{1B}[1A"
        try program.store(3).write(status, to: FileName.status)
        let output = try program.run("cli", "status").output
        #expect(output.contains("T9\u{FFFD}[2K") && output.contains("Details: pack\u{FFFD}[1A"))
        #expect(output.contains("/a\u{FFFD}Backed up"))
        #expect(!output.contains("\u{1B}") && !output.contains("\u{9B}"))
        #expect(!output.contains("/a\n"))
        let choice = try program.run("cli", "snapshots").output
        #expect(choice.contains("  T9\u{FFFD}[2K") && !choice.contains("\u{1B}"))
    }

    @Test func oneCommandBacksUpToAllAndRestoreAsksFromWhere() async throws {
        let output = try program.run("cli", "backup").output
        #expect(output.hasPrefix("Backup disk\nThe backup starts now"))
        #expect(output.contains("\n\nT7\nThe backup starts now"))
        #expect(output.contains("\n\nT8\nThe backup starts now"))
        try await waitForAll()
        for index in names.indices { #expect(try outcome(index) == complete) }
        let status = try program.run("cli", "status").output
        for name in names { #expect(status.contains("\(name)\nBacked up\n")) }

        // One more only in the second one.
        try program.write("newer, and longer", to: "one.txt")
        try await program.destination(1).backUpNow()
        try await program.waitForJob(1)
        #expect(try repositories.map { try $0.snapshots().count } == [1, 2, 1])

        // Nobody guesses which ones are meant.
        for arguments in [["snapshots"], ["restore", "/a", "--into", "guessed"]] {
            for more in [[], ["--from", "T9"]] {
                let (process, file) = try program.start(["cli"] + arguments + more)
                process.waitUntilExit()
                let words = try String(contentsOf: file, encoding: .utf8)
                #expect(process.terminationStatus != 0)
                #expect(words.contains("  Backup disk\n  T7\n  T8"), "\(words)")
            }
        }
        #expect(
            !FileManager.default.fileExists(atPath: program.folder.appending(path: "guessed").path))
        for (name, text) in [("backup disk", "one"), ("T7", "newer, and longer"), ("t8", "one")] {
            let count = try program.run("cli", "snapshots", "--from", name).output
                .split(separator: "\n").count
            #expect(count == (name == "T7" ? 2 : 1))
            let restore = try program.run(
                "cli", "restore", program.source.path, "--into", "from \(name)", "--from", name)
            #expect(restore.code == 0, "\(restore.output)")
            let file = program.folder.appending(
                path: "from \(name)" + program.source.path + "/one.txt")
            #expect(try String(contentsOf: file, encoding: .utf8) == text)
        }
    }

    @Test func onlyOneRunsAndEachStopsAlone() async throws {
        let running = try await startAllWithASlowBackup()
        let status = try program.run("cli", "status").output
        #expect(status.split(separator: "Waiting for its turn").count == 3, "\(status)")
        let waiting = names.indices.filter { $0 != running }

        // Stopped while it waits: no attempt, and the one that runs goes on.
        try await program.destination(waiting[0]).stop()
        try await program.waitForJob(waiting[0])
        #expect(try outcome(waiting[0]) == nil)
        #expect(try phase(running) == .backingUp && phase(waiting[1]) == .waiting)
        // The hourly repair of one does not end the backup of another.
        for index in names.indices { try await program.destination(index).repairBackgroundJob() }
        #expect(try phase(running) == .backingUp && phase(waiting[1]) == .waiting)

        // The next one starts by itself.
        try await program.destination(running).stop()
        try await program.waitForJob(running)
        #expect(try outcome(running) == .stopped)
        try await program.wait { try phase(waiting[1]) == .backingUp }
        let output = try program.run("cli", "stop").output
        #expect(output.contains("\(names[waiting[1]])\nThe backup is being stopped."))
        #expect(output.contains("\(names[running])\nNo backup is running."))
        try await program.waitForJob(waiting[1])
        #expect(try outcome(waiting[1]) == .stopped)
    }

    /// However the running one ends, the next one gets its turn at once.
    @Test func afterACrashTheNextOneGoesOn() async throws {
        let running = try await startAllWithASlowBackup()
        try program.killJob(running)
        try await program.waitForJob(running)
        try await program.wait {
            try names.indices.contains { try $0 != running && phase($0) == .backingUp }
        }
        #expect(try outcome(running) == nil && !program.isBackupRunning(running))
        #expect(try program.run("cli", "stop").code == 0)
        try await waitForAll()
    }

    @Test(arguments: 0..<3)
    func aProblemWithOneDoesNotHideTheOthers(damaged: Int) async throws {
        let store = try program.store(damaged)
        try Data("damaged".utf8).write(to: store.folder.appending(path: FileName.status))
        let status = try program.run("cli", "status")
        #expect(status.code != 0)
        #expect(status.output.split(separator: "No backup yet.").count == 3)
        // Below its name, and with stderr elsewhere not at all.
        let problem = "\(names[damaged])\nBackfetch "
        #expect(status.output.contains(problem))
        let (process, output) = try program.start(["cli", "status"], errors: .nullDevice)
        process.waitUntilExit()
        let answers = try String(contentsOf: output, encoding: .utf8)
        #expect(answers.contains("\(names[damaged])\n") && !answers.contains(problem))
        // Its next backup is the way out.
        #expect(try program.run("cli", "backup").code == 0)
        try await waitForAll()
        for index in names.indices { #expect(try outcome(index) == complete) }
        #expect(try program.run("cli", "status").code == 0)

        // Known damage is said where it is.
        var record = Status()
        record.damage = "pack x"
        try store.write(record, to: FileName.status)
        for (index, name) in names.enumerated() {
            let output = try program.run("cli", "snapshots", "--from", name).output
            #expect(output.contains(Status.damageWarning) == (index == damaged))
        }
    }

    @Test func withDamagedSettingsEverythingSaysSo() throws {
        let id = try program.id(1).uuidString
        try Data("damaged".utf8).write(to: program.root.folder.appending(path: FileName.config))
        for arguments in [
            ["run", id], ["cli", "status"], ["cli", "backup"], ["cli", "stop"],
            ["cli", "snapshots", "--from", "T7"],
        ] {
            let (process, output) = try program.start(arguments)
            process.waitUntilExit()
            #expect(process.terminationStatus != 0)
            #expect(
                try String(contentsOf: output, encoding: .utf8).contains(
                    DamagedSettings().description))
        }
        for repository in repositories { #expect(try repository.snapshots().isEmpty) }
        let log = try String(contentsOf: program.backend().installation.log.url, encoding: .utf8)
        #expect(
            log.contains(
                "  Location \(id.prefix(4)): The background job gave up. DamagedSettings.\n"))
    }

    @Test(arguments: 0..<3)
    func removedDuringABackupItIsNoLongerMentioned(removed: Int) async throws {
        _ = try await startAllWithASlowBackup()
        let id = try program.id(removed)
        try await program.backend().remove(id)
        let left = names.enumerated().filter { $0.offset != removed }.map(\.element)
        let status = try program.run("cli", "status").output
        #expect(!status.contains("\(names[removed])\n"))
        for name in left { #expect(status.contains("\(name)\n")) }
        #expect(try !program.saved.folders().contains(id))

        // One of the others has its turn now, or still.
        try await program.wait { try [0, 1].contains { try phase($0) == .backingUp } }
        #expect(try program.run("cli", "stop").code == 0)
        for index in 0..<2 { try await program.waitForJob(index) }
        // Launchd could still start it.
        let late = try program.run("run", id.uuidString)
        #expect(late.code != 0 && late.output.contains("no longer in the list"))
        #expect(try !program.saved.folders().contains(id))
        let absent = try program.run("cli", "snapshots", "--from", names[removed])
        #expect(absent.code != 0 && absent.output.contains("There is no backup location"))
    }

    /// Whatever dies, the others neither lose anything nor wait for ever.
    @Test func killedAtAnyMomentNoneHarmsAnother() async throws {
        for round in 0..<6 {
            try program.write("round \(round)", to: "\(round).txt")
            let killed = round % 3
            #expect(try program.run("cli", "backup").code == 0)
            usleep(UInt32.random(in: 0..<3_000_000))
            try program.killJob(killed)
            try await waitForAll()
            for index in names.indices where index != killed {
                #expect(try outcome(index) == complete, "round \(round)")
            }
        }
        #expect(try program.run("cli", "backup").code == 0)
        try await waitForAll()
        for (index, repository) in repositories.enumerated() {
            #expect(try outcome(index) == complete)
            #expect(try repository.output(["check", "--read-data"]).exit.code == 0)
            let newest = try #require(try repository.snapshots().max { $0.time < $1.time })
            #expect(
                try repository.files(in: newest.id, folder: program.source.path).count == 7)
        }
    }

    @Test func withoutAnyDestinationTerminalSaysSo() async throws {
        for _ in names { try await program.backend().remove(program.id()) }
        for command in ["status", "backup", "stop", "snapshots"] {
            let result = try program.run("cli", command)
            #expect(result.code != 0)
            #expect(result.output.contains("There is no backup location, so nothing is"))
        }
    }
}
