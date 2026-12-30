import BackfetchCore
import BackfetchTestSupport
import Foundation
import Synchronization
import Testing

@testable import Backfetch
@testable import BackfetchEngine

/// The real program in a temporary folder, with a stand-in for launchd, a password that everybody knows, and the
/// real restic. Nothing of it touches the settings, the Keychain or the launchd of this Mac.
final class RealProgram: Sendable {
    private let scratch: Scratch
    var folder: URL { scratch.url }
    /// Our own folder.
    let root: JSONStore
    let source: URL
    /// Of the destination that there is from the beginning.
    private let firstID = UUID()

    static let restic = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appending(path: "vendor/restic/restic")

    /// Next to the bundle with the tests.
    static let program = Bundle(for: RealProgram.self).bundleURL
        .deletingLastPathComponent().appending(path: "Backfetch")

    /// - Parameter isSetUp: whether to do in short what setup does. It then backs up `source`.
    init(isSetUp: Bool = true) throws {
        let files = FileManager.default
        scratch = try Scratch()
        let folder = scratch.url
        source = folder.appending(path: "source")
        for name in ["source", "Backfetch.app/Contents/MacOS"] {
            try files.createDirectory(
                at: folder.appending(path: name), withIntermediateDirectories: true)
        }
        root = try JSONStore(folder: folder.appending(path: "Application Support"))
        try scratch.createQuickRepository()
        try files.createSymbolicLink(
            at: folder.appending(path: "restic"), withDestinationURL: Self.restic)
        try files.createSymbolicLink(
            at: folder.appending(path: "Backfetch.app/Contents/MacOS/Backfetch"),
            withDestinationURL: Self.program)
        try writeScript(Self.launchd, to: "launchctl")
        if !isSetUp { return }
        try write("one", to: "one.txt")
        try backend().installation.secrets.add("test-password", for: SecretName.recoveryKey)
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
        // The folder cannot be removed while a disk is mounted in it.
        disks.withLock { $0.removeAll() }
    }

    // MARK: A backup disk

    /// Where it is mounted.
    var disk: URL { folder.appending(path: "disk", directoryHint: .isDirectory) }
    /// The same for further disks, from 2.
    func disk(_ number: Int) -> URL {
        folder.appending(path: "disk \(number)", directoryHint: .isDirectory)
    }
    private let disks = Mutex<[URL: MemoryDisk]>([:])

    /// Makes one in memory. Setup refuses a disk image that is stored on the disk of the home folder.
    func createDisk() throws { try create(disk, name: "Test") }

    /// Its name is "Disk 2", "Disk 3" and so on.
    func createDisk(_ number: Int) throws { try create(disk(number), name: "Disk \(number)") }

    private func create(_ folder: URL, name: String) throws {
        let new = try MemoryDisk(at: folder, name: name)
        disks.withLock { $0[folder] = new }
    }

    private func made(_ folder: URL) throws -> MemoryDisk {
        try #require(disks.withLock { $0[folder] })
    }

    func attachDisk() throws { try made(disk).mount() }

    func attachDisk(_ number: Int) throws { try made(disk(number)).mount() }

    func detachDisk() throws { try made(disk).unmount() }

    func detachDisk(_ number: Int) throws { try made(disk(number)).unmount() }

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
        try scratch.write(text, to: "source/" + path)
    }

    func writeScript(_ script: String, to name: String) throws {
        try scratch.writeScript(script, to: name)
    }

    /// Takes no space on the disk but minutes to read.
    func createSlowFile(in folder: String = "source") throws {
        try scratch.createSparseFile(folder + "/slow", gigabytes: 400)
    }

    func writeRandomFile(_ path: String = "source/random", megabytes: Int) throws {
        try scratch.writeRandomFile(path, megabytes: megabytes)
    }

    func removeSlowFile(in folder: String = "source") throws {
        try FileManager.default.removeItem(at: self.folder.appending(path: folder + "/slow"))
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

    /// Like `waitUntil`, but if it takes too long, it shows what the job wrote. A loop of its own, because a condition
    /// that is handed on would no longer run on the thread of the caller.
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
