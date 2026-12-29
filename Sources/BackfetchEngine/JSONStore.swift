import BackfetchCore
import Foundation

/// Keeps small JSON files that only the user can read, such as the configuration and the status, in
/// one folder. Not for secrets: those go into a ``SecretStore``.
public struct JSONStore: Sendable {
    /// The folder with the files.
    public let folder: URL

    /// Checks the folder and creates it if needed. The folder around it must exist.
    public init(folder: URL) throws {
        guard mkdir(folder.path, 0o700) == 0 || errno == EEXIST else {
            throw POSIXFailure("mkdir")
        }
        // "Exists" is also the answer for a file, and for a link to a disk that is not connected.
        // There every file would seem to be missing.
        close(try Self.open(folder))
        self.folder = folder
    }

    /// Neither checks nor creates the folder. If it is not there, every file is missing.
    init(unchecked folder: URL) { self.folder = folder }

    /// Reads a file. Returns nil only if it does not exist. A damaged file is an error, because
    /// carrying on with defaults could hide that backups have stopped.
    public func read<Value: Decodable>(_ type: Value.Type, from name: String) throws -> Value? {
        let file = folder.appending(path: name)
        do {
            return try JSONDecoder().decode(type, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            var link = stat()
            if lstat(file.path, &link) == 0, link.st_mode & S_IFMT == S_IFLNK {
                throw UnreadableFile(path: file.path, reason: "it is a link that leads nowhere")
            }
            return nil
        } catch {
            throw UnreadableFile(path: file.path, reason: "\(error)")
        }
    }

    /// Writes a file. After a crash or power cut there is either the old or the new content,
    /// never a mixture.
    public func write(_ value: some Encodable, to name: String) throws {
        try write(value, to: name, isFlushed: true)
    }

    /// - Parameter isFlushed: whether to wait until it is on the disk. Without that, the file can be lost or
    ///   damaged after a power cut.
    func write(_ value: some Encodable, to name: String, isFlushed: Bool) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)

        // Its own name each time, in case two programs write the same file at once.
        let temporary = folder.appending(path: ".\(name).\(UUID().uuidString)").path
        do {
            try Self.write(data, path: temporary, isFlushed: isFlushed)
            guard rename(temporary, folder.appending(path: name).path) == 0 else {
                throw POSIXFailure("rename")
            }
        } catch {
            unlink(temporary)
            throw error
        }
        if !isFlushed { return }
        // The new name is only safe once the folder is on the disk too.
        let descriptor = try Self.open(folder)
        defer { close(descriptor) }
        try Self.flush(descriptor)
    }

    /// Whether there is anything with this name.
    func has(_ name: String) throws -> Bool {
        var info = stat()
        if lstat(folder.appending(path: name).path, &info) == 0 { return true }
        guard errno == ENOENT else { throw POSIXFailure("lstat") }
        return false
    }

    /// Keeps a file that cannot be used under another name as well, before a new one takes its place. It stays where
    /// it is until then, so that it never seems to be missing.
    func keepCopy(of name: String, now: Date) throws {
        let time = now.formatted(.iso8601.dateSeparator(.omitted).timeSeparator(.omitted))
        let file = folder.appending(path: name).path
        let copy = "\(file).unreadable-\(time)"
        if link(file, copy) == 0 || errno == EEXIST { return }
        // Something that is not even a file, such as a link that leads nowhere.
        guard rename(file, copy) == 0 else { throw POSIXFailure("rename") }
    }

    /// Removes a file. It is fine if there is none.
    func remove(_ name: String) throws {
        guard unlink(folder.appending(path: name).path) == 0 || errno == ENOENT else {
            throw POSIXFailure("unlink")
        }
    }

    private static func open(_ folder: URL) throws -> Int32 {
        let descriptor = Darwin.open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXFailure("open") }
        return descriptor
    }

    private static func write(_ data: Data, path: String, isFlushed: Bool) throws {
        let descriptor = Darwin.open(path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXFailure("open") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        if isFlushed { try flush(descriptor) }
        try handle.close()
    }

    /// `fsync` alone may leave the data in the cache of the disk. Not every file system knows the
    /// stronger call.
    private static func flush(_ descriptor: Int32) throws {
        guard fcntl(descriptor, F_FULLFSYNC) == 0 || fsync(descriptor) == 0 else {
            throw POSIXFailure("fsync")
        }
    }
}

/// A file that is there but cannot be used.
public struct UnreadableFile: DetailedError {
    /// Where it is.
    public var path: String
    /// What is wrong with it.
    public var reason: String

    /// For the user.
    public var description: String {
        "Backfetch cannot read one of its own files. This does not harm the backups you have. Restart the Mac and try "
            + "again."
    }

    /// For programmers.
    public var details: String? { "cannot read \(path): \(reason)" }
}
