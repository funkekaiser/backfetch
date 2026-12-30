import BackfetchCore
import BackfetchTestSupport
import Foundation
import Security
import Testing

@testable import Backfetch
@testable import BackfetchEngine

/// The job and the Terminal commands together, as a user has them.
struct RealProgramTests {
    private let program: RealProgram

    init() throws { program = try RealProgram() }

    /// "Back Up Now" does not care about the connection. The hourly start does, but only for a server.
    @Test func onAHotspotAServerWaitsUnlessTheUserAsks() throws {
        let hotspot = ["BACKFETCH_TEST_HOTSPOT": "1"]
        func outcome() throws -> Status.Outcome? {
            let result = try program.run(
                "run", program.id().uuidString, environment: hotspot)
            #expect(result.code == 0, "\(result.output)")
            return try program.status()?.lastAttempt?.outcome
        }
        #expect(try outcome() == .complete(vanished: []))

        let key = try #require(
            SSHHostKey(
                rawValue:
                    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcH"
            ))
        // Nothing listens there.
        let server = SavedDestination(
            destination: .sftp(
                try .init(user: "me", host: "127.0.0.1", port: 1, path: "a", hostKey: key)),
            repositoryID: "none")
        try program.saved.change { settings in
            for old in settings.destinations { settings.remove(old.id) }
            settings.add(server)
        }
        #expect(try outcome() == .waitingForWiFi)
        try BackupRequest.make(in: program.store())
        guard case .failed(_, let details?) = try outcome() else {
            Issue.record("it did not try")
            return
        }
        // restic does not always pass on what ssh says.
        #expect([.noConnection, .noSession].contains(KnownCause(in: details)), "\(details)")
    }

    @Test func backUpChangeBackUpAndRestore() async throws {
        #expect(try program.run("cli", "status").output.contains("No backup yet."))
        try program.write("first", to: "Fotos/Köln [1].txt")
        #expect(try await program.backUp() == .complete(vanished: []))
        try program.write("second, and longer", to: "Fotos/Köln [1].txt")
        // Not due yet, but asked for.
        #expect(try await program.backUp() == .complete(vanished: []))
        #expect(try program.run("cli", "status").output.contains("was complete (just now)"))

        let list = try program.run("cli", "snapshots").output.split(separator: "\n")
        #expect(list.count == 2 && list.allSatisfy { $0.hasSuffix("complete") })
        // By default the newest one.
        let restore = try program.run(
            "cli", "restore", program.source.path, "--into", "restored")
        #expect(restore.code == 0 && restore.output.contains("Everything is restored"))
        let restored = program.folder.appending(path: "restored" + program.source.path).path
        #expect(
            FileManager.default.contentsEqual(atPath: program.source.path, andPath: restored))

        let oldest = try #require(list.last?.prefix(8))
        #expect(
            try program.run(
                "cli", "restore", program.source.path, "--backup", String(oldest), "--into", "old"
            ).code == 0)
        let old = program.folder.appending(path: "old\(program.source.path)/Fotos/Köln [1].txt")
        #expect(try String(contentsOf: old, encoding: .utf8) == "first")

        // Never over something that is there.
        let again = try program.run("cli", "restore", program.source.path, "--into", "old")
        #expect(again.code != 0 && again.output.contains("already exists"))
        let absent = try program.run("cli", "restore", "/nowhere", "--into", "absent")
        #expect(absent.code != 0 && absent.output.contains("Not in this backup"))
    }

    /// Any program of the user can start the command.
    @Test func withoutTheOwnerNothingIsRestored() async throws {
        _ = try await program.backUp()
        let before = try FileManager.default.contentsOfDirectory(atPath: program.folder.path)
        let restore = try program.run(
            "cli", "restore", program.source.path, "--into", "restored",
            environment: ["BACKFETCH_TEST_OWNER_REFUSES": "1"])
        #expect(restore.code != 0)
        #expect(restore.output.contains("Restoring from this backup"))
        #expect(restore.output.contains("Nothing was restored"))
        #expect(restore.output.contains("recovery sheet"))
        let after = try FileManager.default.contentsOfDirectory(atPath: program.folder.path)
        // Only the file with what the command has written.
        #expect(Set(after).subtracting(before).allSatisfy { $0.hasPrefix("output-") })
        #expect(try program.run("cli", "restore", "--help").output.contains("Over SSH"))
    }

    /// macOS takes "ü" stored as one letter and as two for the same name, restic does not.
    @Test func aNameTypedDifferentlyIsExplained() async throws {
        try program.write("text", to: "Other")
        // Foundation would store it, and hand it over as an argument, as two.
        let stored = try #require(fopen(program.source.path + "/\u{DC}bung", "w"))
        fclose(stored)
        _ = try await program.backUp()
        let typed = program.source.path + "/U\u{308}bung"
        let only = try program.run("cli", "restore", typed, "--into", "only")
        #expect(only.code != 0 && only.output.contains("Not in this backup"))
        #expect(only.output.contains("spelled exactly as in the backup"))
        let one = try program.run(
            "cli", "restore", typed, program.source.path + "/Other", "--into", "one")
        #expect(one.code != 0 && one.output.contains("Missing or damaged"))
        #expect(one.output.contains("spelled exactly as in the backup"))
        // A name with a line break cannot look like two messages.
        let two = try program.run(
            "cli", "restore", "/a\nEverything is restored", program.source.path + "/Other",
            "--into",
            "two")
        #expect(two.code != 0 && two.output.contains("/a\u{FFFD}Everything is restored"))
    }

    @Test func aRestoreNamesGapsAndDamagedBackups() async throws {
        try program.write("text", to: "readable")
        try program.write("text", to: "secret")
        let secret = program.source.appending(path: "secret").path
        #expect(chmod(secret, 0) == 0)
        _ = try await program.backUp()
        let incomplete = try #require(try program.repository.snapshots().first)
        #expect(!incomplete.isComplete)
        #expect(chmod(secret, 0o600) == 0)
        _ = try await program.backUp()
        let newest = try #require(
            try program.repository.snapshots().first { $0.id != incomplete.id })
        let file = URL(filePath: program.repository.restic.repository.replacing("local:", with: ""))
            .appending(path: "snapshots/\(newest.id)")
        try FileManager.default.removeItem(at: file)
        try Data("damaged".utf8).write(to: file)

        let restore = try program.run("cli", "restore", program.source.path, "--into", "restored")
        #expect(restore.code == 0)
        #expect(restore.output.contains("Some backups in this location cannot be read"))
        #expect(restore.output.contains("this backup may have gaps"))

        let missing = program.source.appending(path: "missing").path
        let gap = try program.run(
            "cli", "restore", program.source.path, missing, "--into", "gap")
        #expect(gap.code != 0 && gap.output.contains("Missing or damaged: \(missing)"))
        #expect(gap.output.contains("/gap (incomplete)\n"))
        #expect(gap.output.contains("Until it is finished, the files are in: "))
        #expect(gap.output.contains("/gap (not finished)\n"))
        #expect(
            FileManager.default.fileExists(
                atPath: program.folder.appending(path: "gap (incomplete)").path
                    + secret
                    .replacing("/secret", with: "/readable")))

        // Which backups rely on data that is gone is not known, so their labels say nothing about it.
        #expect(try !program.run("cli", "snapshots").output.contains(Status.damageWarning))
        var status = try #require(try program.status())
        status.damage = "pack x"
        try program.store().write(status, to: FileName.status)
        #expect(try program.run("cli", "snapshots").output.contains(Status.damageWarning))
    }

    /// From nothing to restored files, through the windows.
    @Test @MainActor func setUpBackUpAndRestore() async throws {
        let program = try RealProgram(isSetUp: false)
        let home = program.folder.appending(path: "home")
        let files = [
            "Documents/Köln [1].txt", ".ssh/config",
            "Library/Mobile Documents/com~apple~CloudDocs/a.txt",
            "Library/Mobile Documents/iCloud~md~obsidian/b.txt", "Library/Mail/left out",
        ]
        for file in files { try program.write("content of \(file)", to: "../home/\(file)") }
        try program.createDisk()
        #expect(try program.run("cli", "status").output.contains("not set up"))

        let backend = try program.backend()
        let mac = TestMac(home: home.path)
        mac.folder = program.disk
        let app = AppModel(backend: backend, mac: mac)
        await app.repairJobs()
        #expect(app.needsSetup && !app.needsAttention)
        #expect(!FileManager.default.fileExists(atPath: backend.launchJobs.folder.path))

        let setup = SetupModel(
            backend: backend, mac: mac,
            onFinish: { await app.added($0.id, jobProblem: $0.jobProblem) })
        setup.pickFolder()
        for _ in 0..<2 { await setup.next() }
        await setup.askForFolders()
        #expect(setup.access?.isEmpty == false && setup.blocked.isEmpty)
        let groups = try #require(setup.sheet).key.text.split(separator: "-").map(String.init)
        await setup.next()
        for number in setup.groups { setup.typed[number] = groups[number - 1] }
        #expect(try program.run("cli", "status").output.contains("not set up"))
        await setup.next()
        #expect(setup.step == .done && setup.problem == nil)

        // Nobody asked for the first backup.
        try await program.waitForJob()
        #expect(try program.status()?.lastAttempt?.outcome == .complete(vanished: []))
        #expect(try await app.one.backend.situation() == .idle(#require(try program.status())))
        #expect(try program.run("cli", "status").output.contains("was complete"))
        await app.repairJobs()
        #expect(app.title == "Backed up" && !app.needsAttention && mac.notices.isEmpty)

        app.restore.open(app.destinations)
        let restore = try #require(app.restore.model)
        await restore.load()
        #expect(restore.snapshots?.map(\.isComplete) == [true])
        #expect(restore.trail == [home.path] && restore.items?.count == 3)
        await restore.restore(
            restore.toRestore, from: try #require(restore.snapshot), into: program.folder)
        guard case .done(.complete, let restored) = restore.work else {
            Issue.record("\(restore.work)")
            return
        }
        // Everything else has to be the same.
        try FileManager.default.removeItem(at: home.appending(path: "Library/Mail"))
        #expect(
            FileManager.default.contentsEqual(
                atPath: home.path, andPath: restored.path + home.path))

        // The other choice counts from the next backup on.
        try program.write("mail", to: "../home/Library/Mail/new")
        let settings = SettingsModel(app)
        #expect(settings.opensAtLogin && settings.scope == .myFiles)
        await settings.setScope(.everything)
        await settings.setOpensAtLogin(false)
        #expect(settings.problem == nil)
        let first = try program.status()?.lastSnapshot
        await app.backUpNow()
        #expect(app.problem == nil)
        try await program.wait { try program.status()?.lastSnapshot != first }
        try await program.waitForJob()
        let newest = try #require(try await app.one.backend.snapshots().first)
        #expect(
            try await app.one.backend.files(in: newest.id, folder: "\(home.path)/Library/Mail")
                .count == 1)
        await app.repairJobs()
        #expect(app.one.jobProblem == nil)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: backend.launchJobs.folder.path)
                == ["app.backfetch.job.\(program.id().uuidString).plist"])
    }

    @Test func theJobOnlyBacksUpIfItIsTime() throws {
        #expect(try program.runJob().code == 0)
        #expect(try program.runJob().code == 0)
        #expect(try program.repository.snapshots().count == 1)
        // An unreadable status must not stop all later backups.
        try Data("damaged".utf8).write(
            to: program.store().folder.appending(path: FileName.status))
        #expect(try program.runJob().code == 0)
        #expect(try program.repository.snapshots().count == 2)
        #expect(try program.status()?.lastComplete != nil)
    }

    /// The job, the app and Terminal write the same file. None of it says what the files or the folders are called.
    @Test func theLogIsThereAndHasNoNames() async throws {
        await #expect(throws: (any Error).self) { try await program.backend().logFile() }
        #expect(try await program.backUp() == .complete(vanished: []))
        try await program.waitForJob()
        let log = try String(contentsOf: await program.backend().logFile(), encoding: .utf8)
        let place = "  Disk \(try program.id().uuidString.prefix(4)): "
        #expect(log.contains(place + "Backup started, asked for by the user. Backfetch "))
        #expect(log.contains(place + "Backup ended: complete.\n"))
        #expect(!log.contains(program.folder.path) && !log.contains("one.txt"))
    }

    /// Only a new backup puts the status aside, so it must be possible to ask for one.
    @Test func anUnreadableStatusStopsNeitherBackupNorStop() async throws {
        #expect(try await program.backUp() == .complete(vanished: []))
        try Data("damaged".utf8).write(
            to: program.store().folder.appending(path: FileName.status))
        #expect(try program.run("cli", "status").code != 0)
        #expect(try program.run("cli", "stop").output == "No backup is running.\n")
        #expect(try await program.backUp() == .complete(vanished: []))
        #expect(try program.repository.snapshots().count == 2)
    }

    @Test func withoutSetupNothingIsBackedUp() throws {
        let id = try program.id().uuidString
        try program.saved.removeFolder(of: program.id())
        try program.root.remove(FileName.config)
        #expect(try program.run("cli", "status").output.contains("not set up"))
        for arguments in [["run", id], ["run"], ["cli", "backup"], ["cli", "snapshots"]] {
            let (process, output) = try program.start(arguments)
            process.waitUntilExit()
            #expect(process.terminationStatus != 0)
            #expect(
                try String(contentsOf: output, encoding: .utf8).contains(
                    arguments == ["run"] ? "no longer in the list" : "not set up"))
        }
        #expect(try program.repository.snapshots().isEmpty)
    }

    @Test func stopEndsTheBackupAndTheNextOneWorks() async throws {
        #expect(try program.run("cli", "stop").output == "No backup is running.\n")
        try program.createSlowFile()
        #expect(try program.run("cli", "backup").code == 0)
        try await program.wait {
            try program.run("cli", "status").output.contains(" files, ")
        }
        #expect(
            try program.run("cli", "backup").output
                == "A backup is already running or waiting for its turn.\n")
        #expect(try program.run("cli", "stop").output.contains("being stopped"))
        try await program.waitForJob()
        #expect(try !program.isBackupRunning())
        #expect(
            try program.status()?.lastAttempt?.outcome
                == .stopped)

        try program.removeSlowFile()
        #expect(try await program.backUp() == .complete(vanished: []))
    }

    @Test func turnedOffDuringABackupItStopsAndMakesNoMore() async throws {
        #expect(try await program.backUp() == .complete(vanished: []))
        try program.createSlowFile()
        #expect(try program.run("cli", "backup").code == 0)
        try await program.wait { try program.run("cli", "status").output.contains(" files, ") }
        let backend = try program.backend()
        try await backend.turnOff()
        try await program.waitForJob()
        #expect(try !program.isBackupRunning())
        #expect(try program.run("cli", "status").output.hasPrefix("Turned off\nNo backups are"))
        // As launchd would start it if it still had the job.
        try program.store().remove(FileName.status)
        for arguments in [["run", try program.id().uuidString], ["cli", "backup"]] {
            let (process, output) = try program.start(arguments)
            process.waitUntilExit()
            #expect(process.terminationStatus != 0)
            #expect(try String(contentsOf: output, encoding: .utf8).contains("is turned off"))
        }
        #expect(try program.repository.snapshots().count == 1)
        #expect(!(try program.run("cli", "snapshots").output.isEmpty))

        try program.removeSlowFile()
        try await backend.turnOn()
        try await program.waitForJob()
        #expect(try program.status()?.lastAttempt?.outcome == .complete(vanished: []))
        #expect(try program.repository.snapshots().count == 2)
    }

    /// Something can always hang in a way that nobody has thought of.
    @Test func aJobThatDoesNotStopEndsAnyway() async throws {
        let marker = program.folder.appending(path: "waiting").path
        // Only during the backup itself. Before it, the job would soon give up by itself, because nothing answers.
        try program.writeScript(
            """
            for argument in "$@"; do
              if [ "$argument" = backup ]; then
                trap '' INT
                touch '\(marker)'
                while :; do sleep 0.1; done
              fi
            done
            exec '\(RealProgram.restic.path)' "$@"
            """, to: "restic")
        #expect(
            try program.run(
                "cli", "backup", environment: ["BACKFETCH_TEST_STOP_LIMIT": "1"]
            ).code == 0)
        try await program.wait { FileManager.default.fileExists(atPath: marker) }
        #expect(try program.isBackupRunning())
        #expect(try program.run("cli", "stop").code == 0)
        try await program.waitForJob()
        #expect(try !program.isBackupRunning())
        // It had no time to say how it went, only that it had its turn. The next one is made as usual.
        let status = try #require(try program.status())
        #expect(status.lastAttempt == nil && status.summary(now: .now) == "No backup yet.")
        try program.killJob()
        try program.writeScript("exit 1", to: "restic")
        #expect(try program.runJob().code == 0)
        #expect(try program.status()?.lastAttempt != nil)
    }

    /// The lock says whether a backup is running, also right after the job was killed.
    @Test func aKilledJobIsNotTakenForARunningOne() async throws {
        try program.createSlowFile()
        #expect(try program.run("cli", "backup").code == 0)
        try await program.wait { try program.run("cli", "status").output.contains(" files, ") }
        #expect(try program.isBackupRunning())
        try program.killJob()
        try await program.waitForJob()
        #expect(try !program.isBackupRunning())
        // Left behind, and means nothing now.
        #expect(try program.store().read(BackupProgress.self, from: FileName.progress) != nil)
        #expect(try program.run("cli", "status").output.contains("No backup yet."))
    }

    @Test func killedAtAnyMomentItLosesNothingThatWasStored() async throws {
        for round in 0..<8 {
            try program.write("round \(round)", to: "\(round).txt")
            #expect(try program.run("cli", "backup").code == 0)
            let milliseconds = UInt32.random(in: 0..<2500)
            usleep(milliseconds * 1000)
            try program.killJob()
            try await program.waitForJob()
            #expect(try !program.isBackupRunning(), "killed after \(milliseconds) ms")
            #expect(try program.run("cli", "status").code == 0, "killed after \(milliseconds) ms")
        }
        #expect(try await program.backUp() == .complete(vanished: []))
        #expect(try program.repository.output(["check", "--read-data"]).exit.code == 0)
        for snapshot in try program.repository.snapshots() where snapshot.isOurs {
            #expect(!(try program.repository.files(in: snapshot.id, folder: "/")).isEmpty)
        }
        #expect(
            try program.run("cli", "restore", program.source.path, "--into", "restored").code == 0)
        #expect(
            FileManager.default.contentsEqual(
                atPath: program.source.path,
                andPath: program.folder.appending(path: "restored" + program.source.path).path))
    }

    @Test func ofTwoStartsAtOnceOneBacksUp() throws {
        try program.writeRandomFile(megabytes: 50)
        let id = try program.id().uuidString
        let jobs = try [program.start(["run", id]), program.start(["run", id])]
        for job in jobs { job.process.waitUntilExit() }
        #expect(try program.repository.snapshots().count == 1)
        #expect(try program.status()?.lastAttempt?.outcome == .complete(vanished: []))
        #expect(jobs.contains { $0.process.terminationStatus == 0 })
        // The other one either came to the lock too late, or was so late that a backup was no longer due.
        let outputs = try jobs.map { try String(contentsOf: $0.output, encoding: .utf8) }
        #expect(outputs.contains(""))
        #expect(
            outputs.allSatisfy {
                $0.isEmpty
                    || $0.hasPrefix(
                        "A backup to this location or a restore from it is already running.")
            })
    }

    /// Like the released app, except that a name stands in for the certificate.
    private func signedProgram(version: String) throws -> URL {
        let copy = program.folder.appending(path: "Signed")
        try? FileManager.default.removeItem(at: copy)
        try FileManager.default.copyItem(at: RealProgram.program, to: copy)
        try sign(
            copy, as: "app.backfetch.version-\(version)",
            "-r=designated => identifier \"app.backfetch.version-\(version)\"")
        return copy
    }

    private func signRestic(as name: String) throws {
        let restic = program.folder.appending(path: "restic")
        try FileManager.default.removeItem(at: restic)
        try FileManager.default.copyItem(at: RealProgram.restic, to: restic)
        try sign(restic, as: name)
    }

    private func sign(_ file: URL, as name: String, _ more: String...) throws {
        let result = try Tool.run(
            URL(filePath: "/usr/bin/codesign"),
            ["--force", "--sign", "-", "--identifier", name] + more + [file.path], timeout: 120)
        try #require(result.code == 0, "\(result.errors)")
    }

    @Test func aSignedAppRefusesAnotherProgramInPlaceOfRestic() throws {
        try signRestic(as: "app.example.other")
        let job = try program.start(
            ["run", program.id().uuidString], program: signedProgram(version: "1"))
        job.process.waitUntilExit()
        guard case .failed(let reason, _) = try program.status()?.lastAttempt?.outcome else {
            Issue.record("it was used")
            return
        }
        #expect(reason.contains("A part of the Backfetch app was changed"))
        #expect(try program.repository.snapshots().isEmpty)
    }

    /// Runs `body` while a job of a signed app waits for its turn, which can take hours, then lets the job go on to its end.
    private func whileASignedJobWaits(_ body: (pid_t) throws -> Void) throws {
        try signRestic(as: "app.backfetch.restic")
        let store = try program.store()
        func startAndWait() throws -> Process {
            let job = try program.start(
                ["run", program.id().uuidString], program: signedProgram(version: "1"))
            let limit = ContinuousClock.now + .seconds(300)
            while try store.read(BackupProgress.self, from: FileName.progress)?.phase != .waiting {
                try #require(job.process.isRunning && ContinuousClock.now < limit)
                usleep(20_000)
            }
            do {
                try body(job.process.processIdentifier)
            } catch {
                job.process.terminate()
                throw error
            }
            return job.process
        }
        let job = try BackupLock.inTurn(
            in: program.root, onWait: {}, shouldStop: { nil }, startAndWait)
        try #require(job).waitUntilExit()
    }

    /// It has not started restic until then.
    @Test func aJobGoesOnIfTheAppIsUpdatedWhileItWaits() throws {
        try whileASignedJobWaits { _ in
            _ = try signedProgram(version: "2")
            try signRestic(as: "app.backfetch.restic")
        }
        #expect(try program.status()?.lastAttempt?.outcome == .complete(vanished: []))
    }

    /// The keychain then refuses, as it does for other reasons that need the recovery key.
    @Test func whoWasUpdatedMeanwhileIsNotAskedForTheKey() throws {
        try whileASignedJobWaits { job in
            let refused = KeychainFailure(status: errSecAuthFailed)
            func reason() -> any Error { KeychainStore.refusal(refused, of: job) }
            #expect(reason() as? KeychainFailure == refused)

            let file = program.folder.appending(path: "Signed")
            let moved = program.folder.appending(path: "Moved")
            try FileManager.default.moveItem(at: file, to: moved)
            #expect(reason() as? KeychainFailure == refused)

            try FileManager.default.moveItem(at: moved, to: file)
            try FileManager.default.removeItem(at: file)
            let removed = try #require(reason() as? ReplacedApp)
            #expect(removed.description.contains("Quit Backfetch and open it again"))
            #expect(removed.details?.isEmpty == false)

            _ = try signedProgram(version: "2")
            let replaced = try #require(reason() as? ReplacedApp)
            #expect(replaced.status == errSecCSStaticCodeChanged)
            // The menu shows it.
            let sentences = Explanation(replaced).brief.matches(of: /[.!?](?=\s|$)/).count
            #expect(sentences <= 3)
        }
    }

    @Test func aDevelopmentBuildNeverUsesTheRealSettings() throws {
        for arguments in [["run", UUID().uuidString], ["cli", "status"], []] {
            let (process, output) = try program.start(arguments, hasTestFolder: false)
            process.waitUntilExit()
            #expect(process.terminationStatus != 0)
            #expect(
                try String(contentsOf: output, encoding: .utf8).contains("development build"))
        }
    }

    /// Any other way would do without the time limit after a stop, and would need permissions of its own.
    @Test func onlyTheJobStartsBackupsAndOnlyOnePlaceCallsLaunchctl() throws {
        let sources = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Sources")
        var (starts, calls): (Set<String>, Set<String>) = ([], [])
        for path in try FileManager.default.subpathsOfDirectory(atPath: sources.path)
        where path.hasSuffix(".swift") {
            let text = try String(contentsOf: sources.appending(path: path), encoding: .utf8)
            if text.contains(/BackupJob(\.init)?\(/) { starts.insert(path) }
            if text.contains("/bin/launchctl") { calls.insert(path) }
        }
        #expect(starts == ["Backfetch/Job/JobStart.swift"])
        #expect(calls == ["BackfetchEngine/LaunchJobs.swift"])
    }
}
