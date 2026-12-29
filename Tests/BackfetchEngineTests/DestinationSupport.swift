import BackfetchCore
import Foundation
import Testing

@testable import BackfetchEngine

struct DestinationTestFailure: Error {
    var message: String
    init(_ message: String) { self.message = message }
}

/// Runs a program to its end, or for at most 30 seconds. `output` has stdout and stderr together.
@discardableResult
func runForDestinationTest(
    _ program: String, _ arguments: [String], in folder: URL, environment: [String: String] = [:],
    input: String = ""
) throws -> (code: Int32, output: String) {
    let id = UUID().uuidString
    let inputFile = folder.appending(path: ".in-\(id)")
    let outputFile = folder.appending(path: ".out-\(id)")
    try Data(input.utf8).write(to: inputFile)
    try Data().write(to: outputFile)
    defer {
        try? FileManager.default.removeItem(at: inputFile)
        try? FileManager.default.removeItem(at: outputFile)
    }
    let process = Process()
    process.executableURL = URL(filePath: program)
    process.arguments = arguments
    process.currentDirectoryURL = folder
    process.environment = environment
    process.standardInput = try FileHandle(forReadingFrom: inputFile)
    let output = try FileHandle(forWritingTo: outputFile)
    process.standardOutput = output
    process.standardError = output
    try process.run()
    // Only against hanging for ever: on a busy Mac, making a disk image can take more than half a minute.
    let stop = DispatchWorkItem { process.terminate() }
    DispatchQueue.global().asyncAfter(deadline: .now() + 120, execute: stop)
    defer { stop.cancel() }
    process.waitUntilExit()
    return (process.terminationStatus, try String(contentsOf: outputFile, encoding: .utf8))
}

extension Scratch {
    /// restic for a destination, prepared by the same code that a real backup uses.
    func restic(
        for destination: Destination, folder: URL, secrets: InMemorySecretStore = .init()
    ) throws -> ResticRunner {
        let connection = Connection(
            store: try JSONStore(folder: folder), secrets: secrets, restic: restic().executable,
            cacheDirectory: url.appending(path: "cache"))
        return try #require(try connection.runner(for: destination, password: "test-password"))
    }

    /// Everything from setup to restore: two whole backups with a change in between, a restore of the
    /// newer one, and a check of the repository.
    func expectWholeBackups(
        to destination: Destination, folder: URL, secrets: InMemorySecretStore = .init()
    ) throws {
        try secrets.add("test-password", for: SecretName.recoveryKey)
        let repository = Repository(
            restic: try restic(for: destination, folder: folder, secrets: secrets))
        let id = UUID()
        for name in [SecretName.s3KeyID, SecretName.s3Secret] {
            if let secret = try secrets.secret(for: name) {
                try secrets.entries(of: id).add(secret, for: name)
            }
        }
        let root = try JSONStore(folder: folder)
        let source = path(of: "source")
        try write("first", to: "source/ü.txt")
        try write("stays", to: "source/sub/same.txt")
        try SavedSettings(root: root).save(
            only: Configuration(
                destination: destination, repositoryID: try repository.create(),
                host: try ThisMac.id(),
                sources: [source], exclusions: []), id: id)
        let job = BackupJob(
            root: root, id: id, secrets: secrets, restic: restic().executable,
            cacheDirectory: url.appending(path: "cache"), home: path(of: "home"))
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
        try write("second, and longer", to: "source/ü.txt")
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))

        let newest = try #require(try repository.snapshots().max { $0.time < $1.time })
        let target = url.appending(path: "restored")
        let result = try repository.restore([source], from: newest.id, into: target)
        guard case .complete = result else {
            Issue.record("expected a complete restore, got \(result)")
            return
        }
        for (file, content) in ["ü.txt": "second, and longer", "sub/same.txt": "stays"] {
            let restored = try String(
                contentsOfFile: target.path + source + "/" + file, encoding: .utf8)
            #expect(restored == content)
        }
        #expect(try repository.output(["check", "--read-data"]).exit.code == 0)
    }
}

extension SavedSettings {
    /// Settings with this destination and no other one.
    func save(only configuration: Configuration, id: UUID) throws {
        var destination = SavedDestination(
            id: id, destination: configuration.destination,
            repositoryID: configuration.repositoryID)
        // Also for a disk, so that tests need no server.
        destination.sizeLimit = configuration.sizeLimit
        var settings = BackupSettings(
            host: configuration.host, sources: [], exclusions: configuration.exclusions)
        // Not cleaned, because the file is not either.
        settings.sources = configuration.sources
        settings.selection = configuration.selection
        settings.add(destination)
        try save(settings)
    }

    func configuration(of id: UUID) throws -> Configuration {
        let settings = try #require(try saved())
        return settings.configuration(for: try #require(settings[id: id]))
    }
}

/// A program that runs until this object goes away.
final class DestinationTestServer {
    private let process = Process()
    private let log: URL

    init(
        _ program: String, _ arguments: [String], in folder: URL,
        environment: [String: String] = [:]
    ) throws {
        log = folder.appending(path: ".log-\(UUID().uuidString)")
        try Data().write(to: log)
        process.executableURL = URL(filePath: program)
        process.arguments = arguments
        process.currentDirectoryURL = folder
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        let output = try FileHandle(forWritingTo: log)
        process.standardOutput = output
        process.standardError = output
        try process.run()
    }

    deinit {
        process.terminate()
        // Not `waitUntilExit`, which sometimes misses the end and then waits for ever.
        let limit = ContinuousClock.now + .seconds(10)
        while process.isRunning, ContinuousClock.now < limit { usleep(20_000) }
    }

    /// Waits until the program has written something that matches, and returns the first group.
    func waitForLog(_ pattern: Regex<(Substring, Substring)>) throws -> String {
        let end = Date.now.addingTimeInterval(10)
        while Date.now < end {
            let text = try String(contentsOf: log, encoding: .utf8)
            if let match = text.firstMatch(of: pattern) { return String(match.1) }
            Thread.sleep(forTimeInterval: 0.05)
        }
        throw DestinationTestFailure("the server did not start")
    }
}

/// rclone stands in for real servers, on this Mac only.
enum Rclone {
    static let path = ["/opt/homebrew/bin/rclone", "/usr/local/bin/rclone"]
        .first { FileManager.default.isExecutableFile(atPath: $0) }
    static let missing: Comment = "rclone is not installed (brew install rclone)"

    /// Starts `rclone serve` on a free port, without the user's own configuration.
    static func serve(_ kind: String, _ arguments: [String], in folder: URL) throws -> (
        server: DestinationTestServer, port: Int
    ) {
        let server = try DestinationTestServer(
            try #require(path),
            [
                "serve", kind, "--config", "/dev/null", "--addr", "127.0.0.1:0",
                "--cache-dir", folder.appending(path: "rclone-cache").path,
            ] + arguments, in: folder)
        let port = try server.waitForLog(/(?:listening on |http:\/\/)127\.0\.0\.1:(\d+)/)
        return (server, try #require(Int(port)))
    }
}

/// A small disk image, mounted inside a temporary folder.
final class TestDisk {
    let image: URL
    private var mountPoint: URL?

    /// Makes a new disk, or a copy of another one with the same UUID.
    init(
        in folder: URL, copyOf other: TestDisk? = nil, megabytes: Int = 20,
        fileSystem: String = "HFS+"
    ) throws {
        image = folder.appending(path: "disk-\(UUID().uuidString).dmg")
        if let other {
            try FileManager.default.copyItem(at: other.image, to: image)
        } else {
            try Self.hdiutil(
                [
                    "create", "-size", "\(megabytes)m", "-fs", fileSystem, "-volname", "Test",
                    image.path,
                ])
        }
    }

    deinit { try? detach() }

    func attach(at folder: URL, isReadOnly: Bool = false) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Self.hdiutil(
            ["attach", "-nobrowse", "-noautoopen", "-mountpoint", folder.path, image.path]
                + (isReadOnly ? ["-readonly"] : []))
        mountPoint = folder
    }

    /// Leaves the empty mount point behind.
    func detach() throws {
        guard let mountPoint else { return }
        try Self.hdiutil(["detach", "-force", mountPoint.path])
        self.mountPoint = nil
    }

    private static func hdiutil(_ arguments: [String]) throws {
        let result = try runForDestinationTest(
            "/usr/bin/hdiutil", arguments, in: FileManager.default.temporaryDirectory)
        guard result.code == 0 else { throw DestinationTestFailure(result.output) }
    }
}

extension Status.Outcome {
    /// For tests of what the user reads. The words of restic in the details differ from case to case.
    var withoutDetails: Self {
        if case .failed(let reason, _) = self { .failed(reason: reason) } else { self }
    }
}

/// Writes a file until there is no room for a single byte more, also not a moment later, when macOS can give some space
/// back on APFS. Only on a small disk that a test has made.
func fillDisk(with path: String) throws {
    let folder = (path as NSString).deletingLastPathComponent
    // Never the disk of this Mac, if a test has a mistake.
    try #require(Volumes.space(at: folder).map { $0.size < 1_000_000_000 } == true)
    let file = open(path, O_WRONLY | O_CREAT | O_APPEND, 0o600)
    try #require(file >= 0)
    defer { close(file) }
    for _ in 0..<20 {
        var isFull = true
        for size in [1_000_000, 4096, 1] {
            let bytes = [UInt8](repeating: 7, count: size)
            while Darwin.write(file, bytes, size) > 0 { isFull = false }
            #expect(errno == ENOSPC)
        }
        if isFull { return }
        sleep(1)
    }
    Issue.record("The disk never stayed full.")
}

/// On a busy Mac, macOS sometimes gives up connecting or removing a disk image. A disk that is not removed stays until the
/// next restart. So this tries three times.
func patiently<T>(_ body: () throws -> T) throws -> T {
    for _ in 0..<2 {
        if let result = try? body() { return result }
        sleep(2)
    }
    return try body()
}

/// A disk in memory. Unlike an image in a file, macOS takes it for another disk.
final class MemoryDisk: Sendable {
    private let device: String
    private let mountPoint: URL

    /// Mounts a new one at this folder, which it creates.
    init(at mountPoint: URL) throws {
        self.mountPoint = mountPoint
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        // 40 MB, in blocks of 512 bytes.
        let output = try patiently {
            try Self.run("/usr/bin/hdiutil", "attach", "-nomount", "ram://80000")
        }
        device = String(try #require(output.firstMatch(of: /\/dev\/disk\d+/)).output)
        try Self.run("/sbin/newfs_hfs", "-v", "Test", device)
        try mount()
    }

    deinit {
        // Together, even with force, macOS often says that the disk is busy.
        try? unmount()
        _ = try? patiently { try Self.run("/usr/bin/hdiutil", "detach", "-force", device) }
    }

    func mount() throws {
        try Self.run("/sbin/mount", "-t", "hfs", "-o", "nobrowse", device, mountPoint.path)
    }

    func unmount() throws { try Self.run("/sbin/umount", "-f", mountPoint.path) }

    @discardableResult
    private static func run(_ program: String, _ arguments: String...) throws -> String {
        let result = try runForDestinationTest(
            program, arguments, in: FileManager.default.temporaryDirectory)
        guard result.code == 0 else { throw DestinationTestFailure(result.output) }
        return result.output
    }
}
