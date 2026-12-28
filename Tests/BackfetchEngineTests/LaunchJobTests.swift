import Foundation
import Testing

@testable import BackfetchEngine

/// With a script in place of `launchctl`, so nothing reaches the launchd of this Mac.
struct LaunchJobTests {
    private let scratch: Scratch
    private let store: JSONStore
    private var job: LaunchJob

    /// Answers with the number in the file `answer-<command>`, or 0. Knows the job after `bootstrap`.
    init() throws {
        scratch = try Scratch()
        store = try JSONStore(folder: scratch.url.appending(path: "store"))
        let script = try scratch.fakeRestic(
            #"""
            cd "$(dirname "$0")"
            echo "$*" >>calls
            [ -f "answer-$1" ] && exit "$(cat "answer-$1")"
            case $1 in
              print) [ -f loaded ] || exit 113 ;;
              bootout) [ -f loaded ] || exit 3; rm loaded ;;
              bootstrap) touch loaded ;;
            esac
            exit 0
            """#
        ).executable
        job = LaunchJob(
            program: URL(filePath: "/Applications/Backfetch.app/Contents/MacOS/Backfetch"),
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
                "ProgramArguments": ["/usr/bin/open", "-g", "/Applications/Backfetch.app"],
                "RunAtLoad": true, "AssociatedBundleIdentifiers": ["app.backfetch.Backfetch"],
            ])
        let file = job.folder.appending(path: "app.backfetch.job.plist").path
        #expect(
            calls() == [
                "bootout gui/\(getuid())/app.backfetch.job",
                "print gui/\(getuid())/app.backfetch.job", "bootstrap gui/\(getuid()) \(file)",
            ])
    }

    @Test func repairsOnlyWhatIsWrong() throws {
        #expect(try job.repair(store: store))
        #expect(try !job.repair(store: store))
        // The app was moved.
        var moved = job
        moved.program = URL(filePath: "/Users/Shared/Backfetch.app/Contents/MacOS/Backfetch")
        #expect(try moved.repair(store: store))
        #expect(try !moved.repair(store: store))
        // launchd no longer knows the job.
        try FileManager.default.removeItem(at: scratch.url.appending(path: "loaded"))
        #expect(try moved.repair(store: store))
        try scratch.write("", to: "Library/LaunchAgents/app.backfetch.job.plist")
        #expect(try moved.repair(store: store))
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
        job.program = URL(filePath: "/Users/Shared/Backfetch.app/Contents/MacOS/Backfetch")
        try job.setOpensAtLogin(true)
        #expect(try number() != first)
        #expect(try Data(contentsOf: URL(filePath: file)) == job.loginPlist())
        try job.setOpensAtLogin(false)
        #expect(!FileManager.default.fileExists(atPath: file))
        #expect(calls().isEmpty)
    }

    /// To install the job again would end the backup.
    @Test func repairsNothingWhileABackupRuns() throws {
        let isRepaired = try BackupLock.run(in: store, now: .now) { _ in
            try job.repair(store: store)
        }
        #expect(!isRepaired)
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

    @Test func removingLeavesNothingBehind() throws {
        try job.install()
        try job.setOpensAtLogin(true)
        try job.remove()
        #expect(try FileManager.default.contentsOfDirectory(atPath: job.folder.path).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: scratch.path(of: "loaded")))
        // It is fine if there is nothing.
        try job.remove()
    }

    @Test func refusalsOfLaunchdAreErrors() throws {
        try answer("kickstart", 113)
        #expect(throws: LaunchProblem.notStarted(113)) { try job.start() }
        try answer("kill", 1)
        #expect(throws: LaunchProblem.notStopped(1)) { try job.stop() }
        try answer("bootstrap", 119)
        #expect(throws: LaunchProblem.notTurnedOn(119)) { try job.install() }
        try answer("bootout", 1)
        #expect(throws: LaunchProblem.notTurnedOff(1)) { try job.remove() }
    }

    /// macOS would not find the program any more, and there would be no backups.
    @Test func aProgramThatDoesNotStayWhereItIsIsRefused() throws {
        var other = job
        other.program = URL(
            filePath:
                "/private/var/folders/x/AppTranslocation/1/d/Backfetch.app/Contents/MacOS/Backfetch"
        )
        #expect(throws: LaunchProblem.notMoved) { try other.install() }
        #expect(throws: LaunchProblem.notMoved) { try other.setOpensAtLogin(true) }
        other.program = URL(filePath: "/work/.build/debug/Backfetch")
        #expect(throws: LaunchProblem.noApp) { try other.install() }
        #expect(calls().isEmpty && !FileManager.default.fileExists(atPath: job.folder.path))
    }
}
