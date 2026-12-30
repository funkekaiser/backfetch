import BackfetchTestSupport
import Foundation
import Testing

@testable import BackfetchEngine

/// With a script in place of `launchctl`, so nothing reaches the launchd of this Mac.
struct LaunchJobsTests {
    private let scratch: Scratch
    private let store: JSONStore
    private var jobs: LaunchJobs
    private let id = UUID()
    private var label: String { "app.backfetch.job.\(id.uuidString)" }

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
        jobs = LaunchJobs(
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
        try NSDictionary(contentsOf: jobs.folder.appending(path: "\(label).plist"), error: ())
    }

    @Test func installingLoadsTheJobAndOpeningAtLoginIsOnlyAFile() throws {
        try jobs.install(id)
        #expect(try FileManager.default.contentsOfDirectory(atPath: jobs.folder.path).count == 1)
        try jobs.setOpensAtLogin(true)
        #expect(
            try plist(label) == [
                "Label": label,
                "ProgramArguments": [jobs.program.path, "run", id.uuidString],
                "StartCalendarInterval": ["Minute": 0], "RunAtLoad": true, "StartOnMount": true,
                "ExitTimeOut": 60, "AssociatedBundleIdentifiers": ["app.backfetch.Backfetch"],
            ])
        #expect(
            try plist("app.backfetch.login") == [
                "Label": "app.backfetch.login",
                "ProgramArguments": ["/usr/bin/open", "-g", "-b", "app.backfetch.Backfetch"],
                "RunAtLoad": true, "AssociatedBundleIdentifiers": ["app.backfetch.Backfetch"],
            ])
        let file = jobs.folder.appending(path: "\(label).plist").path
        #expect(
            calls() == [
                "bootout gui/\(getuid())/\(label)",
                "print gui/\(getuid())/\(label)", "bootstrap gui/\(getuid()) \(file)",
            ])
    }

    /// Otherwise a try-out would replace or stop the backups of the normal app.
    @Test func aTryOutHasNamesOfItsOwnAndPassesItsFolderOn() throws {
        var jobs = jobs
        jobs.name = "app.backfetch.other"
        jobs.environment = ["FOLDER": "/made up"]
        try jobs.install(id)
        try jobs.start(id)
        try jobs.stop(id)
        try jobs.setOpensAtLogin(true)
        #expect(
            try FileManager.default.contentsOfDirectory(atPath: jobs.folder.path).sorted()
                == [
                    "app.backfetch.other.job.\(id.uuidString).plist",
                    "app.backfetch.other.login.plist",
                ])
        let plist = try plist("app.backfetch.other.job.\(id.uuidString)")
        #expect(plist["Label"] as? String == "app.backfetch.other.job.\(id.uuidString)")
        #expect(plist["EnvironmentVariables"] as? [String: String] == jobs.environment)
        #expect(
            plist["AssociatedBundleIdentifiers"] as? [String] == ["app.backfetch.other.Backfetch"])
        let calls = calls()
        #expect(calls.count == 5 && calls.allSatisfy { $0.contains("/app.backfetch.other.job") })
    }

    @Test func repairsOnlyWhatIsWrong() throws {
        #expect(try jobs.repair(id, store: store))
        #expect(try !jobs.repair(id, store: store))
        // The app was moved.
        var moved = jobs
        moved.program = try scratch.fakeApp(in: "Shared")
        #expect(try moved.repair(id, store: store))
        #expect(try !moved.repair(id, store: store))
        // launchd no longer knows the job.
        try FileManager.default.removeItem(
            at: scratch.url.appending(path: "loaded-\(label)"))
        #expect(try moved.repair(id, store: store))
        try scratch.write("", to: "Library/LaunchAgents/\(label).plist")
        #expect(try moved.repair(id, store: store))
    }

    @Test func theJobCanBeRemoved() throws {
        let file = jobs.folder.appending(path: "\(label).plist").path
        // Nothing there yet.
        try jobs.remove(id)
        try jobs.install(id)
        try jobs.remove(id)
        #expect(!FileManager.default.fileExists(atPath: file))
        #expect(
            !FileManager.default.fileExists(
                atPath: scratch.url.appending(path: "loaded-\(label)").path))
        // If launchd refuses, at least the file is gone, so the job is not there after the next login.
        try jobs.install(id)
        try answer("bootout", 1)
        #expect(throws: LaunchProblem.notTurnedOff(1)) { try jobs.remove(id) }
        #expect(!FileManager.default.fileExists(atPath: file))
    }

    /// With another content, the job would be installed again on every Mac, and macOS tells the user each time.
    @Test func theFileOfAJobNeverChanges() throws {
        #expect(
            try String(decoding: jobs.jobPlist(id), as: UTF8.self) == """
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
                \t<string>\(label)</string>
                \t<key>ProgramArguments</key>
                \t<array>
                \t\t<string>\(jobs.program.path)</string>
                \t\t<string>run</string>
                \t\t<string>\(id.uuidString)</string>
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

    @Test func whatIsDoneToOneJobReachesNoOther() throws {
        let others = [UUID(), UUID()]
        for id in others + [id] { try jobs.install(id) }
        let files = try others.map { try jobs.jobPlist($0) }
        _ = calls()
        try jobs.start(id)
        try jobs.stop(id)
        try jobs.remove(id)
        let own = try JSONStore(folder: scratch.url.appending(path: "own"))
        #expect(try jobs.repair(id, store: own))
        try jobs.install(id)
        // Any of them on another one would end its backup.
        let calls = calls()
        #expect(!calls.isEmpty && calls.allSatisfy { $0.contains(id.uuidString) })
        for (other, file) in zip(others, files) {
            let path = jobs.folder.appending(path: "app.backfetch.job.\(other.uuidString).plist")
            #expect(try Data(contentsOf: path) == file)
            #expect(try !jobs.repair(other, store: store))
        }
    }

    private func labels() throws -> Set<String> {
        Set(
            try FileManager.default.contentsOfDirectory(atPath: jobs.folder.path)
                .map { String($0.dropLast(".plist".count)) })
    }

    private func isLoaded(_ label: String) -> Bool {
        FileManager.default.fileExists(atPath: scratch.path(of: "loaded-\(label)"))
    }

    /// Of a destination that was removed, and of the versions with fixed places.
    @Test func jobsThatBelongToNoDestinationAreRemoved() throws {
        // Nothing there yet.
        try jobs.removeOthers(than: [])
        let (listed, gone) = (UUID(), UUID())
        try jobs.install(listed)
        let foreign = ["app.backfetch.jobs", "app.backfetch.login", "com.example.job"]
        let old = ["app.backfetch.job", "app.backfetch.job.second"]
        func bringBack() throws {
            try jobs.install(gone)
            for label in old + foreign {
                try scratch.write("x", to: "Library/LaunchAgents/\(label).plist")
                try scratch.write("", to: "loaded-\(label)")
            }
        }
        let label = { (id: UUID) in "app.backfetch.job.\(id.uuidString)" }

        try bringBack()
        _ = calls()
        try jobs.removeOthers(than: [listed])
        #expect(try labels() == Set(foreign + [label(listed)]))
        #expect(old.allSatisfy { !isLoaded($0) } && !isLoaded(label(gone)))
        #expect(isLoaded(label(listed)) && foreign.allSatisfy(isLoaded))
        #expect(!calls().contains { $0.contains(listed.uuidString) })

        // Without a list, nobody knows which of the new ones are still needed.
        try bringBack()
        try jobs.removeOthers(than: nil)
        #expect(try labels() == Set(foreign + [label(listed), label(gone)]))
        #expect(old.allSatisfy { !isLoaded($0) } && isLoaded(label(gone)))

        // If launchd refuses, the next try still finds it.
        try bringBack()
        try answer("bootout", 1)
        #expect(throws: LaunchProblem.notTurnedOff(1)) { try jobs.removeOthers(than: [listed]) }
        #expect(try labels() == Set(foreign + old + [label(listed), label(gone)]))
        try FileManager.default.removeItem(atPath: scratch.path(of: "answer-bootout"))
        try jobs.removeOthers(than: [])
        #expect(try labels() == Set(foreign))
    }

    @Test func openingAtLoginCanBeTurnedOnAndOff() throws {
        var jobs = jobs
        let file = jobs.folder.appending(path: "app.backfetch.login.plist").path
        func number() throws -> Int {
            try #require(
                FileManager.default.attributesOfItem(atPath: file)[.systemFileNumber] as? Int)
        }
        try jobs.setOpensAtLogin(false)
        try jobs.setOpensAtLogin(true)
        let first = try number()
        // Not written again without a reason.
        try jobs.setOpensAtLogin(true)
        #expect(try number() == first)
        // Also not after a move, because it does not contain the path.
        jobs.program = try scratch.fakeApp(in: "Shared")
        try jobs.setOpensAtLogin(true)
        #expect(try number() == first)
        #expect(try Data(contentsOf: URL(filePath: file)) == jobs.loginPlist())
        try jobs.setOpensAtLogin(false)
        #expect(!FileManager.default.fileExists(atPath: file))
        #expect(calls().isEmpty)
    }

    /// To install the job again would end the backup.
    @Test func repairsNothingWhileABackupRuns() throws {
        let isRepaired = try BackupLock.run(in: store) {
            try jobs.repair(id, store: store)
        }
        #expect(!isRepaired)
        // But it is said if the program is no longer there.
        var moved = jobs
        moved.program = scratch.url.appending(path: "Backfetch.app/Contents/MacOS/Backfetch")
        #expect(throws: LaunchProblem.moved) { try moved.repair(id, store: store) }
        #expect(!calls().contains { $0.hasPrefix("boot") })
        #expect(try jobs.repair(id, store: store))
    }

    @Test func startsAndStopsTheJob() throws {
        try jobs.start(id)
        try jobs.stop(id)
        #expect(
            calls() == [
                "kickstart gui/\(getuid())/\(label)",
                "kill SIGTERM gui/\(getuid())/\(label)",
            ])
        // Not running, and not even installed.
        for code in [3, 113] {
            try answer("kill", code)
            try jobs.stop(id)
        }
    }

    @Test func refusalsOfLaunchdAreErrors() throws {
        try answer("kickstart", 113)
        #expect(throws: LaunchProblem.notStarted(113)) { try jobs.start(id) }
        try answer("kill", 1)
        #expect(throws: LaunchProblem.notStopped(1)) { try jobs.stop(id) }
        try answer("bootstrap", 119)
        #expect(throws: LaunchProblem.notTurnedOn(119)) { try jobs.install(id) }
        try answer("bootout", 1)
        #expect(throws: LaunchProblem.notTurnedOff(1)) { try jobs.install(id) }
    }

    /// macOS would not find the program any more, and there would be no backups.
    @Test func aProgramThatDoesNotStayWhereItIsIsRefused() throws {
        var other = jobs
        other.program = URL(
            filePath:
                "/private/var/folders/x/AppTranslocation/1/d/Backfetch.app/Contents/MacOS/Backfetch"
        )
        #expect(throws: LaunchProblem.notMoved) { try other.install(id) }
        other.program = URL(filePath: "/work/.build/debug/Backfetch")
        #expect(throws: LaunchProblem.noApp) { try other.install(id) }
        // Moved away while it was open.
        try FileManager.default.removeItem(at: scratch.url.appending(path: "Applications"))
        #expect(throws: LaunchProblem.moved) { try jobs.install(id) }
        #expect(calls().isEmpty && !FileManager.default.fileExists(atPath: jobs.folder.path))
    }
}
