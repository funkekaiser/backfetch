import BackfetchCore
import Foundation
import Synchronization
import Testing

@testable import Backfetch
@testable import BackfetchEngine

/// The real program in a temporary folder, with a stand-in for launchd, a password that everybody knows, and the
/// real restic. Nothing of it touches the settings, the Keychain or the launchd of this Mac.
final class RealProgram: Sendable {
    let folder: URL
    /// Our own folder.
    let root: JSONStore
    let source: URL
    /// Of the destination that there is from the beginning.
    private let firstID = UUID()

    private static let tests = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
    static let restic = tests.deletingLastPathComponent()
        .appending(path: "vendor/restic/restic")

    /// Next to the bundle with the tests.
    static let program = Bundle(for: RealProgram.self).bundleURL
        .deletingLastPathComponent().appending(path: "Backfetch")

    /// - Parameter isSetUp: whether to do in short what setup does. It then backs up `source`.
    init(isSetUp: Bool = true) throws {
        let files = FileManager.default
        // scripts/test.sh makes a disk in memory for them.
        let disk = ProcessInfo.processInfo.environment["TEST_DISK"].map { URL(filePath: $0) }
        folder = (disk ?? files.temporaryDirectory).appending(
            path: "backfetch-test-\(UUID().uuidString)")
        source = folder.appending(path: "source")
        for name in ["source", "Backfetch.app/Contents/MacOS"]
            + ["data", "index", "locks", "snapshots"].map({ "repo/\($0)" })
        {
            try files.createDirectory(
                at: folder.appending(path: name), withIntermediateDirectories: true)
        }
        root = try JSONStore(folder: folder.appending(path: "Application Support"))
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
        var settings = BackupSettings(
            host: try ThisMac.id(), sources: [source.path], exclusions: [])
        settings.add(
            SavedDestination(
                id: firstID,
                destination: .folder(
                    try Volumes.destination(for: folder.appending(path: "repo"))),
                repositoryID: try repository.open()))
        try saved.save(settings)
        _ = try saved.createStore(of: firstID)
    }

    deinit {
        for name in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        where name.hasPrefix("pid-") { killJob(named: name) }
        for (disk, device) in devices.withLock({ $0 }) {
            // The folder cannot be removed while the disk is mounted in it. Both in one step often fails, because
            // macOS says that the disk is busy.
            try? detach(disk)
            _ = try? Self.patiently {
                try Self.runTool("/usr/bin/hdiutil", "detach", "-force", device)
            }
        }
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: A backup disk

    /// Where it is mounted.
    var disk: URL { folder.appending(path: "disk", directoryHint: .isDirectory) }
    /// The same for further disks, from 2.
    func disk(_ number: Int) -> URL {
        folder.appending(path: "disk \(number)", directoryHint: .isDirectory)
    }
    /// Such as "/dev/disk9" for each one that there is.
    private let devices = Mutex<[URL: String]>([:])

    /// Makes one in memory. Setup refuses a disk image that is stored on the disk of the home folder.
    func createDisk() throws { try create(disk, name: "Test") }

    /// Its name is "Disk 2", "Disk 3" and so on.
    func createDisk(_ number: Int) throws { try create(disk(number), name: "Disk \(number)") }

    private func create(_ disk: URL, name: String) throws {
        try FileManager.default.createDirectory(at: disk, withIntermediateDirectories: false)
        // 40 MB, in blocks of 512 bytes.
        let output = try Self.patiently {
            try Self.runTool("/usr/bin/hdiutil", "attach", "-nomount", "ram://80000")
        }
        let new = String(try #require(output.firstMatch(of: /\/dev\/disk\d+/)).output)
        devices.withLock { $0[disk] = new }
        try Self.runTool("/sbin/newfs_hfs", "-v", name, new)
        try attach(disk)
    }

    func attachDisk() throws { try attach(disk) }

    private func attach(_ disk: URL) throws {
        let device = try #require(devices.withLock { $0[disk] })
        try Self.runTool("/sbin/mount", "-t", "hfs", "-o", "nobrowse", device, disk.path)
    }

    func attachDisk(_ number: Int) throws { try attach(disk(number)) }

    func detachDisk() throws { try detach(disk) }

    func detachDisk(_ number: Int) throws { try detach(disk(number)) }

    private func detach(_ disk: URL) throws { try Self.runTool("/sbin/umount", "-f", disk.path) }

    /// On a busy Mac, macOS sometimes gives up connecting or removing a disk image. A disk that is not removed stays
    /// until the next restart. So this tries three times.
    private static func patiently<T>(_ body: () throws -> T) throws -> T {
        for _ in 0..<2 {
            if let result = try? body() { return result }
            sleep(2)
        }
        return try body()
    }

    @discardableResult
    private static func runTool(_ program: String, _ arguments: String...) throws -> String {
        // On a busy Mac, making a disk can take more than half a minute.
        let result = try Tool.run(URL(filePath: program), arguments, timeout: 120)
        guard result.code == 0 else { throw POSIXError(.EIO, userInfo: [program: result.errors]) }
        return result.output
    }

    // MARK: Running it

    /// What the app works with, put together as in the program itself.
    func backend() throws -> LiveBackend { try TestSurroundings(folder: folder).backend() }

    var saved: SavedSettings { SavedSettings(root: root) }

    /// The ID of a destination in the list, the oldest first.
    func id(_ index: Int = 0) throws -> UUID {
        try #require(try saved.saved()).destinations[index].id
    }

    func destination(_ index: Int = 0) throws -> LiveDestination {
        try backend().live(id(index))
    }

    /// The folder with the status and the lock of a destination.
    func store(_ index: Int = 0) throws -> JSONStore { try saved.store(of: id(index)) }

    /// Does in short what the setup of another destination does, and returns its repository.
    @discardableResult
    func addDestination(named name: String, in folderName: String? = nil) throws -> Repository {
        let new = folder.appending(path: "repo \(folderName ?? name)")
        try FileManager.default.createDirectory(at: new, withIntermediateDirectories: false)
        var added = repository
        added.restic.repository = new.path
        let destination = SavedDestination(
            destination: .folder(try Volumes.destination(for: new)),
            repositoryID: try added.create(), diskName: name)
        try saved.change { $0.add(destination) }
        _ = try saved.createStore(of: destination.id)
        return added
    }

    /// Does what we need of launchd: a job for each label, each at most once and in a process group of its own.
    private static let launchd = #"""
        cd "$(dirname "$0")" || exit 1
        # The test itself calls this too, and has the real ones.
        export HOME="$PWD" BACKFETCH_TEST_FOLDER="$PWD"
        for last; do :; done
        label=$(basename "$last" .plist)
        is_running() { [ -f "pid-$label" ] && kill -0 "$(cat "pid-$label")" 2>/dev/null; }
        argument() {
          /usr/bin/plutil -extract "ProgramArguments.$1" raw -o - "LaunchAgents/$label.plist" 2>/dev/null
        }
        start() {
          is_running && return
          set -m
          Backfetch.app/Contents/MacOS/Backfetch "$(argument 1)" "$(argument 2)" >>log 2>&1 &
          echo $! >"pid-$label"
        }
        echo "$1" >>launchctl-calls
        case $1 in
          print) [ -f "loaded-$label" ] || exit 113 ;;
          bootout)
            [ -f "loaded-$label" ] || exit 3
            rm "loaded-$label"
            is_running && kill -TERM "$(cat "pid-$label")"
            while is_running; do sleep 0.1; done ;;
          bootstrap) [ -f "$3" ] || exit 5; touch "loaded-$label"; start ;;
          kickstart) [ -f "loaded-$label" ] || exit 113; start ;;
          kill) is_running || exit 3; kill -TERM "$(cat "pid-$label")" ;;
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

    /// Starts the program and does not wait for it. The output is stdout and stderr together, unless `errors` takes stderr.
    func start(
        _ arguments: [String], environment: [String: String] = [:], hasTestFolder: Bool = true,
        errors: FileHandle? = nil, program: URL = RealProgram.program
    ) throws -> (process: Process, output: URL) {
        let output = folder.appending(path: "output-\(UUID().uuidString)")
        try Data().write(to: output)
        let process = Process()
        process.executableURL = program
        process.arguments = arguments
        process.environment = ["HOME": folder.path].merging(environment) { _, new in new }
        if hasTestFolder { process.environment?["BACKFETCH_TEST_FOLDER"] = folder.path }
        process.currentDirectoryURL = folder
        process.standardInput = FileHandle.nullDevice
        let handle = try FileHandle(forWritingTo: output)
        process.standardOutput = handle
        process.standardError = errors ?? handle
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

    func status(_ index: Int = 0) throws -> Status? {
        // Before setup, there is no destination yet.
        guard try saved.saved()?.destinations.isEmpty == false else { return nil }
        return try store(index).read(Status.self, from: FileName.status)
    }

    func isBackupRunning(_ index: Int = 0) throws -> Bool {
        try BackupLock.isHeld(in: store(index))
    }

    /// As launchd starts the job.
    func runJob(_ index: Int = 0) throws -> (code: Int32, output: String) {
        try run("run", id(index).uuidString)
    }

    /// Waits for at most five minutes, without blocking the thread: there is only one for all windows.
    func wait(
        isolation: isolated (any Actor)? = #isolation,
        until condition: () throws -> Bool, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let limit = ContinuousClock.now + .seconds(300)
        while try !condition() {
            let log = try? String(contentsOf: folder.appending(path: "log"), encoding: .utf8)
            try #require(
                ContinuousClock.now < limit, "waited too long. The job wrote: \(log ?? "")",
                sourceLocation: sourceLocation)
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    private func job(named file: String) -> pid_t? {
        let text = try? String(contentsOf: folder.appending(path: file), encoding: .utf8)
        return text.flatMap { pid_t($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    private func file(_ id: UUID) -> String { "pid-app.backfetch.job.\(id.uuidString)" }

    func waitForJob(_ index: Int = 0) async throws {
        let file = file(try id(index))
        try await wait { job(named: file).map { kill($0, 0) != 0 } ?? false }
    }

    private func killJob(named file: String) {
        if let job = job(named: file) { kill(-job, SIGKILL) }
    }

    /// Ends the job and what it has started, as launchd does after a crash and macOS when the power goes.
    func killJob(_ index: Int = 0) throws { killJob(named: file(try id(index))) }

    /// "Back up now" in Terminal, to its end.
    func backUp() async throws -> Status.Outcome? {
        let (code, output) = try run("cli", "backup")
        #expect(code == 0, "\(output)")
        try await waitForJob()
        return try status()?.lastAttempt?.outcome
    }
}
