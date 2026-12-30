import BackfetchCore
import BackfetchTestSupport
import Foundation
import Testing

@testable import BackfetchEngine

@Suite(.ownThreads)
struct ResticRunnerTests {
    /// Kept here so that the folder lives as long as the test.
    private let scratch: Scratch

    init() throws { scratch = try Scratch() }

    @Test func backsUpWithTheRealRestic() throws {
        try scratch.write("hello", to: "source/ü file.txt")
        let source = scratch.url.appending(path: "source").path
        let restic = scratch.restic()
        #expect(try restic.run(["init"], onLine: { _ in }).code == 0)

        let lines = Lines()
        let exit = try restic.run(["backup", "--json", "-vv", source], onLine: lines.add)

        var report = BackupReport(sources: [source])
        let messages = lines.all.map(BackupMessage.init)
        for message in messages { report.record(message) }
        guard case .complete = report.result(exitCode: exit.code) else {
            Issue.record("expected a complete backup, got \(lines.all)")
            return
        }
        #expect(!messages.contains { if case .unrecognized = $0 { true } else { false } })
    }

    @Test func aWrongPasswordHasItsOwnExitCode() throws {
        _ = try scratch.restic().run(["init"], onLine: { _ in })
        let exit = try scratch.restic(password: "wrong").run(["snapshots"], onLine: { _ in })
        #expect(exit == .init(code: 12, stopReason: nil))
    }

    @Test func thePasswordIsOnlyOnStdin() throws {
        let restic = try scratch.fakeRestic("env; echo \"args: $*\"; read p; echo \"stdin: $p\"")
        let lines = Lines()
        _ = try restic.run(["backup"], onLine: lines.add)
        #expect(lines.all.filter { $0.contains("test-password") } == ["stdin: test-password"])
    }

    @Test func theEnvironmentIsBuiltFromScratch() throws {
        setenv("AWS_SECRET_ACCESS_KEY_FROM_PARENT", "x", 1)
        var restic = try scratch.fakeRestic("env")
        restic.environment = ["AWS_ACCESS_KEY_ID": "ours"]
        let lines = Lines()
        _ = try restic.run([], onLine: lines.add)
        #expect(lines.all.contains("AWS_ACCESS_KEY_ID=ours"))
        #expect(!lines.all.contains { $0.contains("FROM_PARENT") })
    }

    @Test func readsALotFromBothStreamsAndKeepsAnUnfinishedLastLine() throws {
        let restic = try scratch.fakeRestic(
            """
            i=0; while [ $i -lt 4000 ]; do
              echo "out $i xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx"
              echo "err $i xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx" >&2; i=$((i+1))
            done; printf 'the end'
            """)
        let lines = Lines()
        #expect(try restic.run([], onLine: lines.add).code == 0)
        #expect(lines.all.count == 8001)
        #expect(lines.all.contains("the end"))
    }

    @Test func stopsResticWithSIGINT() throws {
        let restic = try scratch.fakeRestic("exec sleep 30")
        let exit = try restic.run([], onLine: { _ in }, shouldStop: { "enough" })
        #expect(exit == .init(code: 128 + SIGINT, stopReason: "enough"))
    }

    @Test func killsAResticThatIgnoresSIGINT() throws {
        var restic = try scratch.fakeRestic("trap '' INT; exec sleep 30")
        restic.timeToStop = { 1 }
        let exit = try restic.run([], onLine: { _ in }, shouldStop: { "enough" })
        #expect(exit == .init(code: 128 + SIGKILL, stopReason: "enough"))
    }

    /// It could only be killed at once, and would leave its lock behind.
    @Test func startsNothingIfThereIsNoTimeLeftToEndIt() throws {
        var restic = try scratch.fakeRestic("touch '\(scratch.path(of: "started"))'")
        restic.timeToStop = { 0 }
        #expect(
            try restic.run([], onLine: { _ in }, shouldStop: { "enough" }).stopReason == "enough")
        #expect(!FileManager.default.fileExists(atPath: scratch.path(of: "started")))
        // Nobody wants it to stop.
        #expect(try restic.run([], onLine: { _ in }).code == 0)
        #expect(FileManager.default.fileExists(atPath: scratch.path(of: "started")))
    }

    @Test func doesNotWaitForAChildThatKeepsTheStreamsOpen() throws {
        let restic = try scratch.fakeRestic("sleep 12 & exit 3")
        let start = Date.now
        #expect(try restic.run([], onLine: { _ in }).code == 3)
        #expect(Date.now.timeIntervalSince(start) < 10)
    }

    /// Evicting files can slow down the reader, and the last lines are the most important ones.
    @Test func losesNothingWhenReadingTakesLongerThanRestic() throws {
        let restic = try scratch.fakeRestic(
            "i=0; while [ $i -lt 70 ]; do echo $i; i=$((i+1)); done")
        let lines = Lines()
        _ = try restic.run([]) { line in
            Thread.sleep(forTimeInterval: 0.1)
            lines.add(line)
        }
        #expect(lines.all.count == 70)
    }

    /// Not only whole lines count as a sign that there is more to come.
    @Test func waitsForTheEndOfALineThatArrivesSlowly() throws {
        let restic = try scratch.fakeRestic(
            "(for i in 1 2 3 4; do sleep 2; printf $i; done) & exit 0")
        let lines = Lines()
        _ = try restic.run([], onLine: lines.add)
        #expect(lines.all == ["1234"])
    }

    /// A list can be one line of many megabytes.
    @Test func readsAVeryLongLine() throws {
        let restic = try scratch.fakeRestic("head -c 50000000 /dev/zero; echo; echo end")
        let lines = Lines()
        let start = Date.now
        _ = try restic.run([], onLine: lines.add)
        #expect(lines.all.map(\.utf8.count) == [50_000_000, 3])
        // About a second, or 45 on a small and busy Mac. If every piece is searched again: minutes on any Mac.
        #expect(Date.now.timeIntervalSince(start) < 120)
    }

    /// The script goes on only when its first line has arrived.
    @Test func everyLineArrivesAtOnce() throws {
        let marker = scratch.url.appending(path: "arrived").path
        let restic = try scratch.fakeRestic(
            """
            echo first
            i=0; while [ ! -e '\(marker)' ] && [ $i -lt 100 ]; do sleep 0.1; i=$((i+1)); done
            [ -e '\(marker)' ]
            """)
        let exit = try restic.run([]) { _ in
            _ = FileManager.default.createFile(atPath: marker, contents: nil)
        }
        #expect(exit.code == 0)
    }

    @Test func onlyProgramsOfTheSystemAreFound() throws {
        let restic = try scratch.fakeRestic("echo $PATH")
        let lines = Lines()
        _ = try restic.run([], onLine: lines.add)
        #expect(lines.all == ["/usr/bin:/bin:/usr/sbin:/sbin"])
    }

    @Test func survivesAResticThatNeverReadsThePassword() throws {
        #expect(try scratch.fakeRestic("exit 1").run([], onLine: { _ in }).code == 1)
    }
}
