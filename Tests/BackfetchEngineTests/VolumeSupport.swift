import BackfetchCore
import BackfetchTestSupport
import Darwin
import Foundation
import Synchronization
import Testing

@testable import BackfetchEngine

/// Made-up backups of a made-up home folder.
struct MadeUpBackups {
    let scratch: Scratch
    /// With its real path, which restic saves.
    let home: URL
    var runner: ResticRunner

    init() throws {
        scratch = try Scratch()
        try scratch.createQuickRepository()
        try scratch.write("hello", to: "home/Documents/a.txt")
        let path = try #require(realpath(scratch.url.appending(path: "home").path, nil))
        defer { free(path) }
        home = URL(filePath: String(cString: path), directoryHint: .isDirectory)
        runner = scratch.restic()
    }

    var repository: Repository { Repository(restic: runner) }

    func write(_ text: String, to path: String) throws {
        try scratch.write(text, to: "home/\(path)")
    }

    /// The time is in UTC. Returns the ID.
    @discardableResult
    func backUp(_ time: String = "2026-12-29 12:00:00", label: String = "complete") throws -> String
    {
        var repository = Repository(restic: scratch.restic())
        repository.restic.environment["TZ"] = "UTC"
        let (exit, lines) = try repository.output([
            "backup", "--json", "--host", "h", "--tag", "backfetch,\(label)", "--time", time, "--",
            home.path,
        ])
        try Repository.throwIfFailed(exit, lines)
        return try #require(
            try repository.snapshots().max { $0.time < $1.time && $1.time < .now }?.id)
    }

    func volume(
        place: String = "T7", listLimit: Duration = .seconds(300),
        patience: TimeInterval = 120,
        freeSpace: @escaping @Sendable () -> Int64 = { 1_000_000_000 },
        renew: @escaping VolumeRepository.Renewal = { _ in nil },
        lastAttempt: @escaping @Sendable () -> Status.Attempt? = { nil }
    ) -> BackupVolume {
        BackupVolume(
            repository: repository, place: place, parent: volumes, isHidden: true,
            listLimit: listLimit, patience: patience, freeSpace: freeSpace,
            renew: renew,
            status: {
                var status = Status()
                if let attempt = lastAttempt() { status.record(attempt) }
                return status
            })
    }

    /// Only the server, without mounting it.
    func server() throws -> VolumeServer {
        let jobs = VolumeJobs(lock: NSCondition())
        let snapshots = try repository.snapshots()
        let repository = VolumeRepository(repository)
        let contents = scratch.url.appending(path: "contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        return try VolumeServer(
            jobs: jobs,
            tree: VolumeTree(
                snapshots: snapshots, repository: repository, jobs: jobs, listLimit: .seconds(300)),
            contents: VolumeContents(
                folder: contents, repository: repository, jobs: jobs,
                freeSpace: { 1_000_000_000 }))
    }

    /// Where the volumes are mounted.
    var volumes: URL { scratch.url.appending(path: "volumes") }

    /// Mounts a volume, and removes it afterwards in any case.
    func withVolume(
        _ volume: BackupVolume? = nil, _ body: (BackupVolume, URL) async throws -> Void
    ) async throws {
        let volume = volume ?? self.volume()
        let folder = try await volume.startWithAccess()
        do {
            try await body(volume, folder)
        } catch {
            try? await volume.stop()
            throw error
        }
        try await volume.stop()
        #expect(!NFSMount.isMounted(folder))
        #expect(try leftovers() == [])
    }

    func leftovers() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: volumes.path)
    }

    /// The folder of the only backup.
    static func newest(in volume: URL) throws -> URL {
        let day = try #require(try names(in: volume).last)
        let time = try #require(try names(in: volume.appending(path: day)).last)
        return volume.appending(path: day).appending(path: time)
    }

    static func names(in folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }
}

extension BackupVolume {
    /// For tests that open something on it. See `waitForAccess()`.
    func startWithAccess() async throws -> URL {
        let folder = try await start()
        try await waitForAccess()
        return folder
    }
}

/// Reads a file with the system calls, so that the reason of a failure is known.
func readFile(_ file: URL) throws -> Data {
    let descriptor = open(file.path, O_RDONLY)
    guard descriptor >= 0 else { throw POSIXFailure("open") }
    defer { close(descriptor) }
    var result = Data()
    var buffer = [UInt8](repeating: 0, count: 1 << 16)
    while true {
        let count = read(descriptor, &buffer, buffer.count)
        guard count >= 0 else { throw POSIXFailure("read") }
        if count == 0 { return result }
        result += buffer[..<count]
    }
}

func attributes(of file: URL) throws -> [String: Data] {
    let size = listxattr(file.path, nil, 0, XATTR_NOFOLLOW)
    guard size >= 0 else { throw POSIXFailure("listxattr") }
    var names = [UInt8](repeating: 0, count: size)
    names.withUnsafeMutableBytes { buffer in
        _ = listxattr(
            file.path, buffer.baseAddress?.assumingMemoryBound(to: CChar.self), size, XATTR_NOFOLLOW
        )
    }
    var result: [String: Data] = [:]
    for name in names.split(separator: 0).map({ String(decoding: $0, as: UTF8.self) })
    where name != "com.apple.provenance" {
        var value = [UInt8](
            repeating: 0, count: max(0, getxattr(file.path, name, nil, 0, 0, XATTR_NOFOLLOW)))
        guard getxattr(file.path, name, &value, value.count, 0, XATTR_NOFOLLOW) == value.count
        else {
            throw POSIXFailure("getxattr")
        }
        result[name] = Data(value)
    }
    return result
}

func setAttribute(_ name: String, _ value: Data, on file: URL) throws {
    let result = value.withUnsafeBytes {
        setxattr(file.path, name, $0.baseAddress, $0.count, 0, XATTR_NOFOLLOW)
    }
    guard result == 0 else { throw POSIXFailure("setxattr") }
}

/// Whether macOS mounts such a volume here. Only the Macs of GitHub may say no, and the tests then say so.
enum VolumeSupport {
    static let missing: Comment = "this Mac of GitHub does not mount NFS volumes"

    static func isThere() async -> Bool {
        guard ProcessInfo.processInfo.environment["CI"] != nil else { return true }
        if let known = known.withLock({ $0 }) { return known }
        var result = false
        do {
            let backups = try MadeUpBackups()
            try backups.backUp()
            let volume = backups.volume()
            try await volume.start()
            try await volume.stop()
            result = true
        } catch {
            print("SKIPPING ALL TESTS WITH A MOUNTED VOLUME: \(error)")
        }
        known.withLock { [result] in $0 = result }
        return result
    }

    private static let known = Mutex<Bool?>(nil)
}
