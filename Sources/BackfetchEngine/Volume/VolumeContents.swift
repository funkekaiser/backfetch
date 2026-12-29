import BackfetchCore
import Darwin
import Foundation
import Synchronization

/// Fetches the contents of files when they are read, and keeps them on this Mac for a short time.
///
/// Small files are fetched together with their neighbours, because each start of restic takes half a second. The
/// copies have no name, so they are gone as soon as we close them or crash.
///
/// Only used while holding the lock of ``VolumeJobs``.
final class VolumeContents: @unchecked Sendable {
    /// How much of a file is on this Mac.
    enum Stored {
        case no
        case coming(Download)
        case complete(FileHandle)
    }

    /// A file that restic is just writing.
    final class Download: Sendable {
        /// Nil if it only becomes readable at the end.
        let file: FileHandle?
        private let lastRead = Mutex(SuspendingClock.now)

        init(file: FileHandle?) { self.file = file }

        func wasRead() { lastRead.withLock { $0 = .now } }
        /// Whether whoever wanted it has given up. While macOS waits, it asks at least every 30 seconds.
        var isAbandoned: Bool {
            lastRead.withLock { $0 }.duration(to: .now) > .seconds(90)
        }
    }

    enum Result: Equatable {
        case bytes([UInt8])
        case notYet
        case failed(NFSError)
    }

    private static let smallFile: Int64 = 2_000_000
    private static let filesAtOnce = 32
    private static let bytesAtOnce: Int64 = 16_000_000
    /// Complete or coming. Each takes one of the 256 files that a program may have open.
    private static let mostFiles = 100
    private static let mostBytes: Int64 = 2_000_000_000

    /// For what is just being fetched. Outside of the home folder, so it is in no backup.
    private let folder: URL
    private let repository: VolumeRepository
    private let jobs: VolumeJobs
    /// In seconds. How long nothing may arrive.
    private let patience: TimeInterval
    /// Bytes that may be used on this Mac.
    private let freeSpace: @Sendable () -> Int64
    /// Those that are complete or coming.
    private var stored: [(node: VolumeNode, lastRead: SuspendingClock.Instant)] = []

    init(
        folder: URL, repository: VolumeRepository, jobs: VolumeJobs, patience: TimeInterval = 120,
        freeSpace: @escaping @Sendable () -> Int64
    ) {
        self.folder = folder
        self.repository = repository
        self.jobs = jobs
        self.patience = patience
        self.freeSpace = freeSpace
    }

    var isEmpty: Bool { stored.isEmpty }

    func read(_ node: VolumeNode, from start: UInt64, count: Int) -> Result {
        let result = stored(node, from: start, count: count)
        node.isAwaited = result == .notYet
        return result
    }

    private func stored(_ node: VolumeNode, from start: UInt64, count: Int) -> Result {
        let size = UInt64(node.data.map { Int64($0.count) } ?? node.entry.size)
        guard start < size else { return .bytes([]) }
        let end = min(start + UInt64(count), size)
        if let data = node.data { return .bytes(Array(data[Int(start)..<Int(end)])) }

        if let index = stored.firstIndex(where: { $0.node === node }) {
            stored[index].lastRead = .now
        }
        switch node.stored {
        case .complete(let file):
            return Self.bytes(of: file, start, end)
        case .coming(let download):
            download.wasRead()
            // The end has to wait until restic says that all of it is right.
            guard let file = download.file, end < size, Self.size(of: file) >= Int64(end) else {
                return .notYet
            }
            return Self.bytes(of: file, start, end)
        case .no:
            if let error = node.recentFailure { return .failed(error) }
            return fetch(node)
        }
    }

    /// Forgets what nobody has read for a minute.
    func removeUnused() {
        remove { $0.duration(to: .now) > .seconds(60) }
    }

    private func remove(where isOld: (SuspendingClock.Instant) -> Bool) {
        stored.removeAll { node, lastRead in
            guard case .complete = node.stored, isOld(lastRead) else { return false }
            node.stored = .no
            return true
        }
    }

    private static func size(of file: FileHandle) -> Int64 {
        var info = stat()
        return fstat(file.fileDescriptor, &info) == 0 ? Int64(info.st_size) : -1
    }

    private static func bytes(of file: FileHandle, _ start: UInt64, _ end: UInt64) -> Result {
        var buffer = [UInt8](repeating: 0, count: Int(end - start))
        let count = pread(file.fileDescriptor, &buffer, buffer.count, off_t(start))
        return count == buffer.count ? .bytes(buffer) : .failed(.unreadable)
    }

    // MARK: - Fetching

    private func fetch(_ node: VolumeNode) -> Result {
        guard let path = node.path, let source = node.source else { return .failed(.unreadable) }
        let nodes = node.mustBeAlone || node.entry.size > Self.smallFile ? [node] : neighbours(node)
        let needed = nodes.reduce(0) { $0 + $1.entry.size }
        makeRoom(files: nodes.count, bytes: needed)
        // Too many are coming, or were not read yet.
        guard stored.count + nodes.count <= Self.mostFiles else { return .notYet }
        let willThereBeRoom = stored.contains {
            if case .coming = $0.node.stored { true } else { $0.node.isAwaited }
        }
        // What is coming has not used all of its space yet.
        let coming = stored.reduce(Int64(0)) {
            if case .coming = $1.node.stored { $0 + $1.node.entry.size } else { $0 }
        }
        guard freeSpace() - coming >= needed else {
            return willThereBeRoom ? .notYet : .failed(.noSpace)
        }

        let name = folder.appending(path: UUID().uuidString)
        if nodes.count == 1, node.mustBeAlone || node.entry.size > Self.smallFile {
            guard let file = Self.create(name) else { return .failed(.unreadable) }
            let download = Download(file: file)
            begin([node], download)
            fetchAlone(node, path: path, snapshotID: source.snapshotID, into: name, file, download)
        } else {
            begin(nodes, Download(file: nil))
            fetchTogether(nodes, snapshotID: source.snapshotID, into: name)
        }
        return .notYet
    }

    private func begin(_ nodes: [VolumeNode], _ download: Download) {
        for node in nodes {
            node.stored = .coming(download)
            stored.append((node, .now))
        }
    }

    /// The file and the small ones after it, then those before it.
    private func neighbours(_ node: VolumeNode) -> [VolumeNode] {
        guard let all = node.parent?.children, let index = all.firstIndex(where: { $0 === node })
        else { return [node] }
        var result = [node]
        var bytes = node.entry.size
        // On a disk that takes "a" and "A" for the same, one would replace the other.
        var names = Set([Self.plainName(node)])
        for other in all[(index + 1)...] + all[..<index] {
            if result.count == Self.filesAtOnce { break }
            guard other.entry.kind == .file, case .no = other.stored, !other.mustBeAlone,
                other.path != nil, other.source === node.source,
                (1...Self.smallFile).contains(other.entry.size),
                bytes + other.entry.size <= Self.bytesAtOnce,
                names.insert(Self.plainName(other)).inserted
            else { continue }
            result.append(other)
            bytes += other.entry.size
        }
        return result
    }

    private static func plainName(_ node: VolumeNode) -> String {
        String(decoding: node.entry.name, as: UTF8.self)
            .folding(options: .caseInsensitive, locale: nil)
    }

    /// Removes what was not read for longest, but no large file that somebody may be reading right now, and nothing
    /// that somebody waits for: it would be fetched again and again if many files are read at the same time.
    private func makeRoom(files: Int, bytes: Int64) {
        var usedBytes = stored.reduce(0) { $0 + $1.node.entry.size }
        for old in stored.sorted(by: { $0.lastRead < $1.lastRead }) {
            let isTooMuch =
                stored.count + files > Self.mostFiles || usedBytes + bytes > Self.mostBytes
                || freeSpace() < bytes
            guard isTooMuch else { return }
            let isLarge = old.node.entry.size > Self.smallFile
            let pause =
                old.node.isAwaited ? VolumeNode.longestPause : isLarge ? .seconds(5) : .zero
            guard case .complete = old.node.stored, old.lastRead.duration(to: .now) > pause else {
                continue
            }
            old.node.stored = .no
            stored.removeAll { $0.node === old.node }
            usedBytes -= old.node.entry.size
        }
    }

    private static func create(_ file: URL) -> FileHandle? {
        let descriptor = open(file.path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        return descriptor < 0 ? nil : FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    }

    /// restic writes the file from its start to its end, so the beginning can be read before it is complete.
    private func fetchAlone(
        _ node: VolumeNode, path: String, snapshotID: String, into name: URL, _ file: FileHandle,
        _ download: Download
    ) {
        let progress = Mutex((size: Int64(0), time: SuspendingClock.now))
        let isFull = Mutex(false)
        let shouldStop: @Sendable () -> String? = { [freeSpace, patience] in
            if download.isAbandoned { return "nobody reads it any more" }
            // Others can fill the disk meanwhile.
            if freeSpace() < 0 {
                isFull.withLock { $0 = true }
                return "no space"
            }
            let size = Self.size(of: file)
            return progress.withLock { last in
                if size != last.size { last = (size, .now) }
                let isStuck = last.time.duration(to: .now) > .seconds(patience)
                return isStuck ? "no answer" : nil
            }
        }
        jobs.add(isForContents: true) { [repository] in
            let isRight: Bool
            do {
                try repository.use { repository in
                    var repository = repository
                    repository.shouldStop = { [old = repository.shouldStop] in
                        old() ?? shouldStop()
                    }
                    progress.withLock { $0.time = .now }
                    let (exit, lines) = try repository.output(
                        ["dump", "--no-lock", "--target", name.path, "--", snapshotID, path])
                    try Repository.throwIfFailed(exit, lines)
                }
                isRight = Self.size(of: file) == node.entry.size
            } catch {
                isRight = false
            }
            unlink(name.path)
            return {
                self.finish(node, isRight ? file : nil)
                if !isRight, !download.isAbandoned {
                    node.failure = (isFull.withLock { $0 } ? .noSpace : .unreadable, .now)
                }
            }
        }
    }

    private func fetchTogether(_ nodes: [VolumeNode], snapshotID: String, into target: URL) {
        let paths = nodes.compactMap(\.path)
        // Even at 100 KB per second it has to be enough.
        let timeLimit =
            patience + Double(nodes.reduce(0) { $0 + $1.entry.size }) / 100_000
        jobs.add(isForContents: true) { [repository, folder] in
            let files: [FileHandle?]
            var isAnswering = true
            do {
                try repository.use {
                    try $0.restoreContents(
                        paths, from: snapshotID, into: target, temporaryFolder: folder,
                        timeLimit: timeLimit)
                }
                files = nodes.map { Self.restored($0, in: target) }
            } catch {
                // Some of them can be right, but not even their size would say which.
                files = nodes.map { _ in nil }
                if case RepositoryError.noAnswer = error { isAnswering = false }
            }
            try? FileManager.default.removeItem(at: target)
            return { [isAnswering] in
                for (node, file) in zip(nodes, files) {
                    self.finish(node, file)
                    guard file == nil else { continue }
                    // One damaged file spoils all of them. But if restic hangs, it would do so for each.
                    if isAnswering {
                        node.mustBeAlone = true
                    } else {
                        node.failure = (.unreadable, .now)
                    }
                }
            }
        }
    }

    private func finish(_ node: VolumeNode, _ file: FileHandle?) {
        if let file {
            node.stored = .complete(file)
            node.failure = nil
        } else {
            node.stored = .no
            stored.removeAll { $0.node === node }
        }
    }

    private static func restored(_ node: VolumeNode, in folder: URL) -> FileHandle? {
        let path = folder.path + "/" + String(decoding: node.entry.name, as: UTF8.self)
        // The permissions are those of the original, which may not even allow its owner to read it.
        guard lchmod(path, 0o600) == 0 else { return nil }
        let descriptor = open(path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        return size(of: file) == node.entry.size ? file : nil
    }
}

extension Repository {
    /// Restores files of one folder, without their attributes. Throws if anything went wrong with any of them.
    fileprivate func restoreContents(
        _ paths: [String], from snapshotID: String, into target: URL, temporaryFolder: URL,
        timeLimit: TimeInterval
    ) throws {
        guard let first = paths.first else { return }
        // Not with URL, which changes the spelling of some names.
        func split(_ path: String) -> (folder: String, name: String) {
            let parts = path.unicodeScalars.split(separator: "/").map(String.init)
            return ("/" + parts.dropLast().joined(separator: "/"), parts.last ?? "")
        }
        let folder = split(first).folder
        try Self.withPatternFile(for: paths.map { "/" + split($0).name }, in: temporaryFolder) {
            let (exit, lines) = try output(
                [
                    "restore", "--no-lock", "--exclude-xattr", "*", "--include-file", $0.path,
                    "--target", target.path, "--", "\(snapshotID):\(folder)",
                ], timeLimit: timeLimit)
            try Self.throwIfFailed(exit, lines)
        }
    }
}
