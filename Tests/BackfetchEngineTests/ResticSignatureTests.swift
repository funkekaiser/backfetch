import BackfetchCore
import BackfetchTestSupport
import Darwin
import Foundation
import Testing

@testable import BackfetchEngine

/// Signed only for this Mac, so without the certificate. That part can only be tried by hand.
@Suite(.ownThreads)
struct ResticSignatureTests {
    private let scratch: Scratch
    private let ours: ResticSignature

    init() throws {
        scratch = try Scratch()
        ours = ResticSignature(requirement: #"identifier "app.backfetch.restic""#)
    }

    /// The real restic, signed with this name.
    private func restic(signedAs name: String) throws -> ResticRunner {
        var restic = scratch.restic()
        let copy = scratch.url.appending(path: name)
        try FileManager.default.copyItem(at: restic.executable, to: copy)
        try sign(copy, as: name)
        restic.executable = copy
        restic.signature = { [ours] in ours }
        return restic
    }

    private func sign(_ program: URL, as name: String) throws {
        let result = try Tool.run(
            URL(filePath: "/usr/bin/codesign"),
            ["--force", "--sign", "-", "--options", "runtime", "--identifier", name, program.path],
            timeout: 120)
        try #require(result.code == 0, "\(result.errors)")
    }

    @Test func ourResticWorksAsUsual() throws {
        let restic = try restic(signedAs: "app.backfetch.restic")
        #expect(try restic.run(["init"], onLine: { _ in }).code == 0)
        #expect(try restic.run(["snapshots"], onLine: { _ in }).code == 0)
    }

    /// The script would write down the key, as a program does that somebody has put in the place of restic.
    @Test func anotherProgramNeverRunsAndGetsNoKey() throws {
        var restic = try scratch.fakeRestic(
            "touch '\(scratch.path(of: "started"))'; cat > '\(scratch.path(of: "key"))'")
        restic.signature = { [ours] in ours }
        #expect(throws: ChangedApp.self) { try restic.run(["snapshots"], onLine: { _ in }) }
        #expect(!FileManager.default.fileExists(atPath: scratch.path(of: "started")))
        #expect(!FileManager.default.fileExists(atPath: scratch.path(of: "key")))
    }

    @Test func aRefusedProgramIsEnded() throws {
        let other = try restic(signedAs: "app.example.other")
        #expect(throws: ChangedApp.self) { try other.run(["init"], onLine: { _ in }) }
        #expect(!FileManager.default.fileExists(atPath: scratch.path(of: "repo")))
        let search = try Tool.run(
            URL(filePath: "/usr/bin/pgrep"), ["-f", other.executable.path], timeout: 120)
        #expect(search.code == 1, "\(search.output)")
    }

    /// Its signature is right then, but a false program could have been there before it and kept the pipe with the key.
    @Test func aProgramThatWasWokenBeforeTheCheckIsRefused() throws {
        let restic = try restic(signedAs: "app.backfetch.restic")
        try scratch.createQuickRepository()
        // As long as nobody writes the password, it waits.
        let input = Pipe()
        let id = try startSuspended(
            [
                restic.executable.path, "--repo", scratch.path(of: "repo"), "--no-cache",
                "snapshots",
            ],
            input: input)
        defer {
            kill(id, SIGKILL)
            var status: Int32 = 0
            waitpid(id, &status, 0)
            try? input.fileHandleForWriting.close()
        }
        try ours.check(id)

        kill(id, SIGCONT)
        let limit = ContinuousClock.now + .seconds(240)
        var refusal: ChangedApp?
        while refusal == nil, ContinuousClock.now < limit {
            do { try ours.check(id) } catch { refusal = error as? ChangedApp }
        }
        #expect(refusal == ChangedApp(status: nil))
        kill(id, SIGSTOP)
        #expect(throws: ChangedApp(status: nil)) { try ours.check(id) }
    }

    private func startSuspended(_ arguments: [String], input: Pipe) throws -> pid_t {
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_START_SUSPENDED))
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_adddup2(&actions, input.fileHandleForReading.fileDescriptor, 0)
        let copies = arguments.map { strdup($0) }
        defer { for copy in copies { free(copy) } }
        var id: pid_t = 0
        try #require(
            posix_spawn(&id, arguments[0], &actions, &attributes, copies + [nil], nil) == 0)
        return id
    }

    /// The forms in which macOS writes it, from `codesign --display --requirements -`.
    @Test func onlyAnAppWithACertificateAsksForOneInRestic() {
        let leaf = #"and certificate leaf = H"e8e7d9d2051e719ed10974454b58459ea026d2a7""#
        #expect(
            ResticSignature.requirement(
                forResticOf: #"identifier "app.backfetch.Backfetch" \#(leaf)"#)
                == #"identifier "app.backfetch.restic" \#(leaf)"#)
        let team =
            #"and anchor apple generic and certificate leaf[subject.OU] = ABCDE12345"#
        #expect(
            ResticSignature.requirement(
                forResticOf: #"identifier "app.backfetch.Backfetch" \#(team)"#)
                == #"identifier "app.backfetch.restic" \#(team)"#)
        // A development build and the program that runs the tests.
        #expect(ResticSignature.requirement(forResticOf: #"cdhash H"34c4b35709710cab""#) == nil)
        #expect(
            ResticSignature.requirement(
                forResticOf: #"identifier "com.apple.dt.xctest" and anchor apple"#)
                == nil)
    }
}
