import Foundation
import Testing

@testable import BackfetchEngine

/// With a script in place of `launchctl`, so nothing reaches the launchd of this Mac.
struct LaunchJobTests {
    private let scratch: Scratch
    private let store: JSONStore
    private var job: LaunchJob

    /// Answers with the number in the file `answer-<command>`, or 0. Knows a job after `bootstrap`.
    init() throws {
        scratch = try Scratch()
        store = try JSONStore(folder: scratch.url.appending(path: "store"))
        let script = try scratch.fakeRestic(
            #"""
            cd "$(dirname "$0")"
            echo "$*" >>calls
            [ -f "answer-$1" ] && exit "$(cat "answer-$1")"
            for last; do :; done
            job=loaded-$(basename "$last" .plist)
            case $1 in
              print) [ -f "$job" ] || exit 113 ;;
              bootout) [ -f "$job" ] || exit 3; rm "$job" ;;
              bootstrap) touch "$job" ;;
            esac
            exit 0
            """#
        ).executable
        job = LaunchJob(
            program: try scratch.fakeApp(),
            folder: scratch.url.appending(path: "Library/LaunchAgents"), launchctl: script)
    }

    private func calls() -> [String] {
        let text = try? String(contentsOf: scratch.url.appending(path: "calls"), encoding: .utf8)
        try? FileManager.default.removeItem(at: scratch.url.appending(path: "calls"))
        return text?.split(separator: "\n").map(String.init) ?? []
    }

    private func answer(_ command: String, _ code: Int) throws {
        try scratch.write("\(code)", to: "answer-\(command)")
    }

    private func plist(_ label: String) throws -> NSDictionary {
        try NSDictionary(contentsOf: job.folder.appending(path: "\(label).plist"), error: ())
    }

    @Test func installingLoadsTheJobAndOpeningAtLoginIsOnlyAFile() throws {
        try job.install()
        #expect(try FileManager.default.contentsOfDirectory(atPath: job.folder.path).count == 1)
        try job.setOpensAtLogin(true)
        #expect(
            try plist("app.backfetch.job") == [
                "Label": "app.backfetch.job",
                "ProgramArguments": [job.program.path, "run"],
                "StartCalendarInterval": ["Minute": 0], "RunAtLoad": true, "StartOnMount": true,
                "ExitTimeOut": 60, "AssociatedBundleIdentifiers": ["app.backfetch.Backfetch"],
            ])
        #expect(
            try plist("app.backfetch.login") == [
                "Label": "app.backfetch.login",
                "ProgramArguments": ["/usr/bin/open", "-g", "-b", "app.backfetch.Backfetch"],
                "RunAtLoad": true, "AssociatedBundleIdentifiers": ["app.backfetch.Backfetch"],
            ])
        let file = job.folder.appending(path: "app.backfetch.job.plist").path
        #expect(
            calls() == [
                "bootout gui/\(getuid())/app.backfetch.job",
                "print gui/\(getuid())/app.backfetch.job", "bootstrap gui/\(getuid()) \(file)",
            ])
    }

    /// Otherwise a try-out would replace or stop the backups of the normal app.
    @Test func aTryOutHasNamesOfItsOwnAndPassesItsFolderOn() throws {
        var job = job
        job.name = "app.backfetch.other"
        job.environment = ["FOLDER": "/made up"]
        try job.install()
        try job.start()
        try job.stop()
        try job.setOpensAtLogin(true)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: job.folder.path).sorted()
                == ["app.backfetch.other.job.plist", "app.backfetch.other.login.plist"])
        let plist = try plist("app.backfetch.other.job")
        #expect(plist["Label"] as? String == "app.backfetch.other.job")
        #expect(plist["EnvironmentVariables"] as? [String: String] == job.environment)
        #expect(
            plist["AssociatedBundleIdentifiers"] as? [String] == ["app.backfetch.other.Backfetch"])
        let calls = calls()
        #expect(calls.count == 5 && calls.allSatisfy { $0.contains("/app.backfetch.other.job") })
    }

    @Test func repairsOnlyWhatIsWrong() throws {
        #expect(try job.repair(store: store))
        #expect(try !job.repair(store: store))
        // The app was moved.
        var moved = job
        moved.program = try scratch.fakeApp(in: "Shared")
        #expect(try moved.repair(store: store))
        #expect(try !moved.repair(store: store))
        // launchd no longer knows the job.
        try FileManager.default.removeItem(
            at: scratch.url.appending(path: "loaded-app.backfetch.job"))
        #expect(try moved.repair(store: store))
        try scratch.write("", to: "Library/LaunchAgents/app.backfetch.job.plist")
        #expect(try moved.repair(store: store))
    }

    @Test func theJobCanBeRemoved() throws {
        let file = job.folder.appending(path: "app.backfetch.job.plist").path
        // Nothing there yet.
        try job.remove()
        try job.install()
        try job.remove()
        #expect(!FileManager.default.fileExists(atPath: file))
        #expect(
            !FileManager.default.fileExists(
                atPath: scratch.url.appending(path: "loaded-app.backfetch.job").path))
        // If launchd refuses, at least the file is gone, so the job is not there after the next login.
        try job.install()
        try answer("bootout", 1)
        #expect(throws: LaunchProblem.notTurnedOff(1)) { try job.remove() }
        #expect(!FileManager.default.fileExists(atPath: file))
    }

    /// With another content, the job would be installed again on every Mac, and macOS tells the user each time.
    @Test func theFileForTheFirstPlaceNeverChanges() throws {
        #expect(
            try String(decoding: job.jobPlist(), as: UTF8.self) == """
                <?xml version="1.0" encoding="UTF-8"?>
                <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
                <plist version="1.0">
                <dict>
                \t<key>AssociatedBundleIdentifiers</key>
                \t<array>
                \t\t<string>app.backfetch.Backfetch</string>
                \t</array>
                \t<key>ExitTimeOut</key>
                \t<integer>60</integer>
                \t<key>Label</key>
                \t<string>app.backfetch.job</string>
                \t<key>ProgramArguments</key>
                \t<array>
                \t\t<string>\(job.program.path)</string>
                \t\t<string>run</string>
                \t</array>
                \t<key>RunAtLoad</key>
                \t<true/>
                \t<key>StartCalendarInterval</key>
                \t<dict>
                \t\t<key>Minute</key>
                \t\t<integer>0</integer>
                \t</dict>
                \t<key>StartOnMount</key>
                \t<true/>
                </dict>
                </plist>

                """)
    }

    @Test func theSecondPlaceHasAJobOfItsOwn() throws {
        let second = job.of(.second)
        try job.install()
        let first = try Data(contentsOf: job.folder.appending(path: "app.backfetch.job.plist"))
        _ = calls()
        try second.install()
        #expect(
            try plist("app.backfetch.job.second") == [
                "Label": "app.backfetch.job.second",
                "ProgramArguments": [job.program.path, "run", "second"],
                "StartCalendarInterval": ["Minute": 30], "RunAtLoad": true, "StartOnMount": true,
                "ExitTimeOut": 60, "AssociatedBundleIdentifiers": ["app.backfetch.Backfetch"],
            ])
        try second.start()
        try second.stop()
        // Lost, and repaired.
        try second.remove()
        let secondStore = try JSONStore(folder: scratch.url.appending(path: "second"))
        #expect(try second.repair(store: secondStore))
        try second.remove()
        // Any of them on the first one would end its backup.
        #expect(calls().allSatisfy { $0.contains("app.backfetch.job.second") })
        #expect(
            try Data(contentsOf: job.folder.appending(path: "app.backfetch.job.plist")) == first)
        #expect(try !job.repair(store: store))
        // And the other way round.
        try second.install()
        _ = calls()
        try job.remove()
        #expect(try job.repair(store: store))
        #expect(!calls().contains { $0.contains("second") })
        #expect(try !second.repair(store: secondStore))
    }

    @Test func openingAtLoginCanBeTurnedOnAndOff() throws {
        var job = job
        let file = job.folder.appending(path: "app.backfetch.login.plist").path
        func number() throws -> Int {
            try #require(
                FileManager.default.attributesOfItem(atPath: file)[.systemFileNumber] as? Int)
        }
        try job.setOpensAtLogin(false)
        try job.setOpensAtLogin(true)
        let first = try number()
        // Not written again without a reason.
        try job.setOpensAtLogin(true)
        #expect(try number() == first)
        // Also not after a move, because it does not contain the path.
        job.program = try scratch.fakeApp(in: "Shared")
        try job.setOpensAtLogin(true)
        #expect(try number() == first)
        #expect(try Data(contentsOf: URL(filePath: file)) == job.loginPlist())
        try job.setOpensAtLogin(false)
        #expect(!FileManager.default.fileExists(atPath: file))
        #expect(calls().isEmpty)
    }

    /// To install the job again would end the backup.
    @Test func repairsNothingWhileABackupRuns() throws {
        let isRepaired = try BackupLock.run(in: store) {
            try job.repair(store: store)
        }
        #expect(!isRepaired)
        // But it is said if the program is no longer there.
        var moved = job
        moved.program = scratch.url.appending(path: "Backfetch.app/Contents/MacOS/Backfetch")
        #expect(throws: LaunchProblem.moved) { try moved.repair(store: store) }
        #expect(!calls().contains { $0.hasPrefix("boot") })
        #expect(try job.repair(store: store))
    }

    @Test func startsAndStopsTheJob() throws {
        try job.start()
        try job.stop()
        #expect(
            calls() == [
                "kickstart gui/\(getuid())/app.backfetch.job",
                "kill SIGTERM gui/\(getuid())/app.backfetch.job",
            ])
        // Not running, and not even installed.
        for code in [3, 113] {
            try answer("kill", code)
            try job.stop()
        }
    }

    @Test func refusalsOfLaunchdAreErrors() throws {
        try answer("kickstart", 113)
        #expect(throws: LaunchProblem.notStarted(113)) { try job.start() }
        try answer("kill", 1)
        #expect(throws: LaunchProblem.notStopped(1)) { try job.stop() }
        try answer("bootstrap", 119)
        #expect(throws: LaunchProblem.notTurnedOn(119)) { try job.install() }
        try answer("bootout", 1)
        #expect(throws: LaunchProblem.notTurnedOff(1)) { try job.install() }
    }

    /// macOS would not find the program any more, and there would be no backups.
    @Test func aProgramThatDoesNotStayWhereItIsIsRefused() throws {
        var other = job
        other.program = URL(
            filePath:
                "/private/var/folders/x/AppTranslocation/1/d/Backfetch.app/Contents/MacOS/Backfetch"
        )
        #expect(throws: LaunchProblem.notMoved) { try other.install() }
        other.program = URL(filePath: "/work/.build/debug/Backfetch")
        #expect(throws: LaunchProblem.noApp) { try other.install() }
        // Moved away while it was open.
        try FileManager.default.removeItem(at: scratch.url.appending(path: "Applications"))
        #expect(throws: LaunchProblem.moved) { try job.install() }
        #expect(calls().isEmpty && !FileManager.default.fileExists(atPath: job.folder.path))
    }
}
