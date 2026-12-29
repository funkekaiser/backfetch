import Darwin
import Foundation

/// The folder on this Mac that belongs to one mounted volume: the place where it is mounted, and the one for contents
/// that are just being fetched. It is outside of the home folder, so neither is ever part of a backup.
final class VolumeFolder: Sendable {
    /// Where the volume is mounted.
    let mountPoint: URL
    /// For contents.
    let contents: URL
    private let folder: URL
    /// Held as long as the volume exists. The system releases it when this process ends, however it ends.
    private let lock: Int32

    /// Creates it, and removes what crashed programs have left.
    ///
    /// - Parameters:
    ///   - name: of the volume.
    ///   - parent: where all of these folders are.
    init(name: String, in parent: URL) throws {
        let parent = try Self.prepared(parent)
        (folder, lock) = try Self.alone(in: parent) {
            Self.removeUnused(in: parent)
            let folder = parent.appending(path: UUID().uuidString)
            guard mkdir(folder.path, 0o700) == 0 else { throw POSIXFailure("mkdir") }
            guard let lock = try Self.lock(folder) else { throw POSIXFailure("flock") }
            return (folder, lock)
        }
        mountPoint = folder.appending(path: name)
        contents = folder.appending(path: "contents")
        guard mkdir(mountPoint.path, 0o700) == 0, mkdir(contents.path, 0o700) == 0 else {
            let failure = POSIXFailure("mkdir")
            remove()
            throw failure
        }
    }

    /// Removes the volume and the folder.
    func remove() {
        Self.remove(folder)
        flock(lock, LOCK_UN)
        close(lock)
    }

    /// Removes the volumes and folders that crashed programs have left.
    static func removeLeftovers(in parent: URL) throws {
        guard FileManager.default.fileExists(atPath: parent.path) else { return }
        let parent = try prepared(parent)
        try alone(in: parent) { removeUnused(in: parent) }
    }

    /// The folder with its real path, because macOS knows a mounted volume only by that.
    private static func prepared(_ parent: URL) throws -> URL {
        try FileManager.default.createDirectory(
            at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let path = realpath(parent.path, nil) else { throw POSIXFailure("realpath") }
        defer { free(path) }
        return URL(filePath: String(cString: path), directoryHint: .isDirectory)
    }

    /// Nobody else creates or removes a folder meanwhile.
    private static func alone<T>(in parent: URL, _ body: () throws -> T) throws -> T {
        let descriptor = open(parent.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXFailure("open") }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_EX) == 0 else { throw POSIXFailure("flock") }
        defer { flock(descriptor, LOCK_UN) }
        return try body()
    }

    /// Nil if a running program has it.
    private static func lock(_ folder: URL) throws -> Int32? {
        let descriptor = open(folder.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXFailure("open") }
        if flock(descriptor, LOCK_EX | LOCK_NB) == 0 { return descriptor }
        close(descriptor)
        return nil
    }

    private static func removeUnused(in parent: URL) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        for name in names where UUID(uuidString: name) != nil {
            let folder = parent.appending(path: name)
            guard let descriptor = try? lock(folder) else { continue }
            remove(folder)
            flock(descriptor, LOCK_UN)
            close(descriptor)
        }
    }

    /// Only our own files are deleted with everything in them, never the place of the volume. What does not work now
    /// is tried again with the next volume.
    private static func remove(_ folder: URL) {
        try? FileManager.default.removeItem(at: folder.appending(path: "contents"))
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names {
            let mountPoint = folder.appending(path: name)
            try? NFSMount.unmount(mountPoint)
            rmdir(mountPoint.path)
        }
        rmdir(folder.path)
    }
}
