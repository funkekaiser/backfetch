import BackfetchCore
import Foundation
import Testing

@testable import Backfetch
@testable import BackfetchEngine

/// The real program in a temporary folder, with a stand-in for launchd, a password that everybody knows, and the
/// real restic. Nothing of it touches the settings, the Keychain or the launchd of this Mac.
final class RealProgram: Sendable {
    let folder: URL
    let store: JSONStore
    let source: URL

    private static let tests = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
    private static let restic = tests.deletingLastPathComponent()
        .appending(path: "vendor/restic/restic")

    /// Next to the bundle with the tests.
    private static let program = Bundle(for: RealProgram.self).bundleURL
        .deletingLastPathComponent().appending(path: "Backfetch")

    /// - Parameter isSetUp: whether to do in short what setup does. It then backs up `source`.
    init(isSetUp: Bool = true) throws {
        let files = FileManager.default
        folder = files.temporaryDirectory.appending(path: "backfetch-test-\(UUID().uuidString)")
        source = folder.appending(path: "source")
        for name in ["source", "Backfetch.app/Contents/MacOS"]
            + ["data", "index", "locks", "snapshots"].map({ "repo/\($0)" })
        {
            try files.createDirectory(
                at: folder.appending(path: name), withIntermediateDirectories: true)
        }
        store = try JSONStore(folder: folder.appending(path: "Application Support"))
        let quick = Self.tests.appending(path: "BackfetchEngineTests/Fixtures/quick-repository")
        for name in ["config", "keys"] {
            try files.copyItem(
                at: quick.appending(path: name), to: folder.appending(path: "repo/\(name)"))
        }
        try files.createSymbolicLink(
            at: folder.appending(path: "restic"), withDestinationURL: Self.restic)
        try files.createSymbolicLink(
            at: folder.appending(path: "Backfetch.app/Contents/MacOS/Backfetch"),
            withDestinationURL: Self.program)
        try writeScript(Self.launchd, to: "launchctl")
        if !isSetUp { return }
        try write("one", to: "one.txt")
        try backend().secrets.add("test-password", for: SecretName.recoveryKey)
        try store.write(
            Configuration(
                destination: .folder(
                    try Volumes.destination(for: folder.appending(path: "repo"))),
                repositoryID: try repository.open(), host: try ThisMac.id(),
                sources: [source.path], exclusions: []), to: FileName.config)
    }

    deinit {
        killJob()
        // The folder cannot be removed while the disk is mounted in it.
        if FileManager.default.fileExists(atPath: disk.path + ".dmg") {
            _ = try? Self.hdiutil(["detach", "-force", disk.path])
        }
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: A backup disk

    /// Where the disk image is mounted.
    var disk: URL { folder.appending(path: "disk", directoryHint: .isDirectory) }

    func createDisk() throws {
        try FileManager.default.createDirectory(at: disk, withIntermediateDirectories: false)
        try hdiutil(
            "create", "-size", "40m", "-fs", "HFS+", "-volname", "Test", disk.path + ".dmg")
        try attachDisk()
    }

    func attachDisk() throws {
        try hdiutil(
            "attach", "-nobrowse", "-noautoopen", "-mountpoint", disk.path, disk.path + ".dmg")
    }

    func detachDisk() throws { try hdiutil("detach", "-force", disk.path) }

    private func hdiutil(_ arguments: String...) throws {
        let (code, errors) = try Self.hdiutil(arguments)
        try #require(code == 0, "\(errors)")
    }

    private static func hdiutil(_ arguments: [String]) throws -> (code: Int32, errors: String) {
        let result = try Tool.run(URL(filePath: "/usr/bin/hdiutil"), arguments, timeout: 60)
        return (result.code, result.errors)
    }

    // MARK: Running it

    /// What the app works with, put together as in the program itself.
    func backend() throws -> LiveBackend { try TestSurroundings(folder: folder).backend() }

    /// Does what we need of launchd: one job at most, in a process group of its own.
    private static let launchd = #"""
        cd "$(dirname "$0")" || exit 1
        # The test itself calls this too, and has the real ones.
        export HOME="$PWD" BACKFETCH_TEST_FOLDER="$PWD"
        is_running() { [ -f pid ] && kill -0 "$(cat pid)" 2>/dev/null; }
        start() {
          is_running && return
          set -m
          Backfetch.app/Contents/MacOS/Backfetch run >>log 2>&1 &
          echo $! >pid
        }
        echo "$1" >>launchctl-calls
        case $1 in
          print) [ -f loaded ] || exit 113 ;;
          bootout) [ -f loaded ] || exit 3; rm loaded ;;
          bootstrap) [ -f "$3" ] || exit 5; touch loaded; start ;;
          kickstart) [ -f loaded ] || exit 113; start ;;
          kill) is_running || exit 3; kill -TERM "$(cat pid)" ;;
          *) exit 64 ;;
        esac
        """#

    var repository: Repository {
        Repository(
            restic: ResticRunner(
                executable: Self.restic, repository: folder.appending(path: "repo").path,
                password: "test-password", cacheDirectory: folder.appending(path: "cache")))
    }

    func write(_ text: String, to path: String) throws {
        let file = source.appending(path: path)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    func writeScript(_ script: String, to name: String) throws {
        let file = folder.appending(path: name)
        try? FileManager.default.removeItem(at: file)
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
    }

    /// Takes no space on the disk but minutes to read.
    func createSlowFile() throws {
        let file = source.appending(path: "slow").path
        try #require(FileManager.default.createFile(atPath: file, contents: nil))
        try #require(truncate(file, 400_000_000_000) == 0)
    }

    /// Cannot be compressed or deduplicated.
    func writeRandomFile(megabytes: Int) throws {
        let random = try #require(FileHandle(forReadingAtPath: "/dev/urandom"))
        try #require(try random.read(upToCount: megabytes * 1_000_000))
            .write(to: source.appending(path: "random"))
    }

    func removeSlowFile() throws {
        try FileManager.default.removeItem(at: source.appending(path: "slow"))
    }

    /// Starts the program and does not wait for it. The output is stdout and stderr together.
    func start(
        _ arguments: [String], environment: [String: String] = [:], hasTestFolder: Bool = true
    ) throws -> (process: Process, output: URL) {
        let output = folder.appending(path: "output-\(UUID().uuidString)")
        try Data().write(to: output)
        let process = Process()
        process.executableURL = Self.program
        process.arguments = arguments
        process.environment = ["HOME": folder.path].merging(environment) { _, new in new }
        if hasTestFolder { process.environment?["BACKFETCH_TEST_FOLDER"] = folder.path }
        process.currentDirectoryURL = folder
        process.standardInput = FileHandle.nullDevice
        let handle = try FileHandle(forWritingTo: output)
        process.standardOutput = handle
        process.standardError = handle
        try process.run()
        return (process, output)
    }

    /// Runs the program to its end.
    @discardableResult
    func run(
        _ arguments: String..., environment: [String: String] = [:]
    ) throws -> (code: Int32, output: String) {
        let (process, output) = try start(arguments, environment: environment)
        process.waitUntilExit()
        return (process.terminationStatus, try String(contentsOf: output, encoding: .utf8))
    }

    func status() throws -> Status? { try store.read(Status.self, from: FileName.status) }

    func isBackupRunning() throws -> Bool { try BackupLock.isHeld(in: store) }

    /// Waits for at most a minute.
    func wait(
        until condition: () throws -> Bool, sourceLocation: SourceLocation = #_sourceLocation
    ) throws {
        let limit = ContinuousClock.now + .seconds(60)
        while try !condition() {
            let log = try? String(contentsOf: folder.appending(path: "log"), encoding: .utf8)
            try #require(
                ContinuousClock.now < limit, "waited too long. The job wrote: \(log ?? "")",
                sourceLocation: sourceLocation)
            usleep(20_000)
        }
    }

    private var job: pid_t? {
        let text = try? String(contentsOf: folder.appending(path: "pid"), encoding: .utf8)
        return text.flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    func waitForJob() throws { try wait { job.map { kill($0, 0) != 0 } ?? false } }

    /// Ends the job and what it has started, as launchd does after a crash and macOS when the power goes.
    func killJob() { if let job { kill(-job, SIGKILL) } }

    /// "Back up now" in Terminal, to its end.
    func backUp() throws -> Status.Outcome? {
        let (code, output) = try run("cli", "backup")
        #expect(code == 0, "\(output)")
        try waitForJob()
        return try status()?.lastAttempt?.outcome
    }
}
