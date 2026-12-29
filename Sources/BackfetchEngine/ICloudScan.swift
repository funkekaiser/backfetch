import BackfetchCore
import Darwin
import Foundation
import Synchronization

/// What in the source folders exists only in iCloud. Looking never downloads anything.
public struct ICloudScan: Sendable {
    /// Files whose content is only in iCloud.
    public private(set) var files: [ICloudFile] = []
    /// Folders whose list of contents is only in iCloud. What is in them is unknown, so it is not
    /// in `files` either.
    public private(set) var folders: [String] = []
    /// Folders and sources that could not be looked at, at least in part.
    public private(set) var unreadable: [MissedItem] = []
    /// Files on this Mac that may have changed without restic noticing it, and folders in which that is
    /// true of every file. Also what could not be looked at, at least in part, because restic may be able to
    /// read it a moment later. One folder instead of its files keeps the list short, because restic
    /// compares every file with every entry: with 200,000 files, `rewrite` took 2.5 seconds for one entry
    /// and 37 for 20,000.
    public private(set) var unnoticed: [String] = []
    /// How many bytes the files take up. One that is only in iCloud counts with its full size.
    public private(set) var size: Int64 = 0
    /// How many of these bytes are in each folder that is directly in one of `foldersToSplit`, by its path. Those are
    /// not in it themselves.
    private(set) var folderSizes: [String: Int64] = [:]

    /// Looks through the sources. Blocks the calling thread.
    ///
    /// Symlinks are not followed, as in restic. Paths are reported the way restic reports them.
    ///
    /// - Parameters:
    ///   - sources: absolute paths, the same as for restic.
    ///   - exclusions: the same as for restic.
    ///   - change: finds the files for ``unnoticed``, or nil if there is nothing to compare with.
    public init(sources: [String], exclusions: [Exclusion], change: UnnoticedChange?) throws {
        try self.init(sources: sources, exclusions: exclusions, change: change, system: .real)
    }

    /// - Parameters:
    ///   - limit: how many seconds nothing may move, not counting sleep. Then this throws
    ///     ``UnansweredFolders``.
    ///   - shouldStop: asked about once a second. With a reason, this throws ``ResticFailure/stopped``.
    init(
        sources: [String], exclusions: [Exclusion], change: UnnoticedChange? = nil,
        foldersToSplit: [String] = [],
        system: FileSystem, limit: TimeInterval = 60, shouldStop: () -> String? = { nil }
    ) throws {
        let watch = WalkWatch()
        // On a thread of its own, because one that a folder holds up cannot be ended.
        Thread.detachNewThread {
            let result = Result {
                var walk = Walk(
                    exclusions: exclusions, change: change, foldersToSplit: foldersToSplit,
                    system: system, watch: watch)
                try DownloadPolicy.withoutDownloads {
                    for source in sources { walk.visit(source: source) }
                }
                return ICloudScan(walk)
            }
            watch.end(with: result)
        }
        self = try watch.wait(limit: limit, shouldStop: shouldStop)
    }

    private init(_ walk: Walk) {
        files = walk.files
        folders = walk.folders
        unreadable = walk.unreadable
        unnoticed = walk.unnoticed()
        size = walk.size
        folderSizes = walk.folderSizes()
    }
}

/// The few system calls that tests replace, because they cannot create iCloud-only files.
struct FileSystem: Sendable {
    /// The file flag that marks an iCloud-only item.
    var iCloudOnlyFlag = UInt32(SF_DATALESS)
    /// Opens a folder for reading, given a null-terminated path. Like `open`, returns -1 and sets
    /// `errno` if that fails.
    var openFolder: @Sendable (UnsafePointer<CChar>) -> Int32 = {
        open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    }

    /// Like `readdir`: returns nil at the end, and also sets `errno` if reading failed.
    var nextEntry: @Sendable (UnsafeMutablePointer<DIR>) -> UnsafeMutablePointer<dirent>? = {
        readdir($0)
    }

    static let real = FileSystem()

    func isICloudOnly(_ info: stat) -> Bool { info.st_flags & iCloudOnlyFlag != 0 }

    func state(_ info: stat) -> FileState {
        FileState(
            size: info.st_size, modified: .init(info.st_mtimespec),
            changed: .init(info.st_ctimespec),
            isRegularFile: info.st_mode & S_IFMT == S_IFREG,
            isICloudOnly: isICloudOnly(info), inode: info.st_ino)
    }
}

extension FileState.Timestamp {
    init(_ time: timespec) { self.init(seconds: time.tv_sec, nanoseconds: time.tv_nsec) }
}

/// Connects the thread that looks through the folders with the one that waits for it.
private final class WalkWatch: Sendable {
    private let steps = Atomic(0)
    private let folder = Mutex<[UInt8]>([])
    private let abandoned = Atomic(false)
    private let result = Mutex<Result<ICloudScan, any Error>?>(nil)
    private let ended = DispatchSemaphore(value: 0)

    /// Nobody waits for the result any more.
    var isAbandoned: Bool { abandoned.load(ordering: .relaxed) }

    /// Called before anything that a folder could hold up.
    func enter(_ path: [UInt8]) {
        folder.withLock { $0 = path }
        step()
    }

    /// Called for every entry, because a very large folder can take longer than the limit.
    func step() { steps.wrappingAdd(1, ordering: .relaxed) }

    func end(with scan: Result<ICloudScan, any Error>) {
        result.withLock { $0 = scan }
        ended.signal()
    }

    func wait(limit: TimeInterval, shouldStop: () -> String?) throws -> ICloudScan {
        var (last, since) = (0, SuspendingClock.now)
        while ended.wait(timeout: .now() + min(1, limit)) == .timedOut {
            if let reason = shouldStop() {
                abandoned.store(true, ordering: .relaxed)
                throw RepositoryError.restic(.stopped, reason: reason)
            }
            let steps = steps.load(ordering: .relaxed)
            if steps != last {
                (last, since) = (steps, .now)
            } else if since.duration(to: .now) >= .seconds(limit) {
                abandoned.store(true, ordering: .relaxed)
                let path = folder.withLock { String(decoding: $0, as: UTF8.self) }
                throw UnansweredFolders(paths: [path])
            }
        }
        guard let result = result.withLock({ $0 }) else { throw CancellationError() }
        return try result.get()
    }
}

/// One pass over all sources. Works on bytes, because a `String` per file would be slow.
private struct Walk {
    let exclusions: [Exclusion]
    let change: UnnoticedChange?
    let system: FileSystem
    let watch: WalkWatch
    var files: [ICloudFile] = []
    var folders: [String] = []
    var unreadable: [MissedItem] = []
    var size: Int64 = 0
    /// Folders still to be listed, with the number of the one in ``measured`` that they are in.
    private var pending: [(path: [UInt8], measured: Int?)] = []
    private let foldersToSplit: Set<[UInt8]>
    private var measured: [(path: [UInt8], size: Int64)] = []
    /// Files, and what could not be looked at.
    private var unnoticedItems: [[UInt8]] = []
    /// Folders that contain something else as well, so they cannot stand for their files. Sources never
    /// do, which also keeps the folders around them out of the list.
    private var mixedFolders: Set<[UInt8]> = []

    private static let slash = UInt8(ascii: "/")

    init(
        exclusions: [Exclusion], change: UnnoticedChange?, foldersToSplit: [String],
        system: FileSystem, watch: WalkWatch
    ) {
        self.foldersToSplit = Set(foldersToSplit.map { Array($0.utf8) })
        self.exclusions = exclusions
        self.change = change
        self.system = system
        self.watch = watch
    }

    mutating func visit(source: String) {
        var path = Array(source.utf8)
        while path.count > 1, path.last == Self.slash { path.removeLast() }

        // Exclusions apply to what is inside a source. restic always takes the source itself.
        mixedFolders.insert(path)
        watch.enter(path)
        var info = stat()
        guard lstat(text(path), &info) == 0 else {
            note(errno, at: path)
            return
        }
        _ = add(path, info, in: nil)
        while !watch.isAbandoned, let (folder, measured) = pending.popLast() {
            list(folder, in: measured)
        }
        watch.enter(path)
        // Folders that are gone count as deleted, unless the whole source went with them, like a
        // disk that was unplugged.
        if lstat(text(path), &info) != 0 { note(errno, at: path) }
    }

    /// Takes note of one item, and of a folder that has to be listed later. Returns whether the folder
    /// around it is mixed because of it.
    ///
    /// - Parameter folder: the number of the one in ``measured`` that it counts for.
    private mutating func add(_ path: [UInt8], _ info: stat, in folder: Int?) -> Bool {
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            // Listing an iCloud-only folder is what would download it.
            if system.isICloudOnly(info) {
                folders.append(text(path))
                return true
            }
            pending.append((path, folder))
            return false
        case S_IFREG where system.isICloudOnly(info):
            files.append(ICloudFile(path: text(path), state: system.state(info)))
            count(info.st_size, in: folder)
            return true
        case S_IFREG:
            // The disk of a virtual machine can be called much larger than what is in it.
            count(min(info.st_size, info.st_blocks * 512), in: folder)
            let isUnnoticed =
                change?.isPossible(
                    modified: .init(info.st_mtimespec), changed: .init(info.st_ctimespec)) ?? false
            if isUnnoticed { unnoticedItems.append(path) }
            return !isUnnoticed
        default:
            return false
        }
    }

    private mutating func count(_ bytes: Int64, in folder: Int?) {
        size += bytes
        if let folder { measured[folder].size += bytes }
    }

    func folderSizes() -> [String: Int64] {
        Dictionary(measured.map { (text($0.path), $0.size) }) { $0 + $1 }
    }

    private mutating func list(_ folder: [UInt8], in outer: Int?) {
        watch.enter(folder)
        var measuredFolder = outer
        if outer == nil, !foldersToSplit.isEmpty, !foldersToSplit.contains(folder) {
            measuredFolder = measured.count
            measured.append((folder, 0))
        }
        let descriptor = (folder + [0]).withUnsafeBytes { bytes in
            bytes.withMemoryRebound(to: CChar.self) { $0.baseAddress.map(system.openFolder) ?? -1 }
        }
        guard descriptor >= 0 else {
            noteUnlessDeleted(errno, at: folder)
            return
        }
        guard let stream = fdopendir(descriptor) else {
            let code = errno
            close(descriptor)
            note(code, at: folder)
            return
        }
        defer { closedir(stream) }

        // One report per kind of problem is enough, even if every file in the folder fails.
        var problems: Set<Int32> = []
        var isMixed = false
        var path = folder
        if path.last != Self.slash { path.append(Self.slash) }
        let prefixLength = path.count
        while !watch.isAbandoned {
            watch.step()
            // The only way to tell the end of the folder from an error.
            errno = 0
            guard let entry = system.nextEntry(stream) else {
                if errno != 0 { problems.insert(errno) }
                break
            }
            path.removeSubrange(prefixLength...)
            let failure = withUnsafeBytes(of: &entry.pointee.d_name) { field -> Int32 in
                let name = field.prefix(Int(entry.pointee.d_namlen))
                if name.elementsEqual(".".utf8) || name.elementsEqual("..".utf8) { return 0 }
                path.append(contentsOf: name)
                if isExcluded(path) { return 0 }
                var info = stat()
                let result = field.withMemoryRebound(to: CChar.self) { name in
                    name.baseAddress.map {
                        fstatat(descriptor, $0, &info, AT_SYMLINK_NOFOLLOW)
                    } ?? -1
                }
                guard result == 0 else { return errno }
                if add(path, info, in: measuredFolder) { isMixed = true }
                return 0
            }
            if failure != 0 { problems.insert(failure) }
        }
        if isMixed || !problems.isEmpty { mixedFolders.insert(folder) }
        for problem in problems.sorted() { noteUnlessDeleted(problem, at: folder) }
    }

    /// Files come and go while we look. A folder that is gone is not a gap.
    private mutating func noteUnlessDeleted(_ code: Int32, at path: [UInt8]) {
        if code != ENOENT { note(code, at: path) }
    }

    private mutating func note(_ code: Int32, at path: [UInt8]) {
        if code == EDEADLK {
            // What macOS answers instead of downloading.
            folders.append(text(path))
            mixedFolders.insert(path)
        } else {
            unreadable.append(MissedItem(path: text(path), reason: String(cString: strerror(code))))
            if change != nil { unnoticedItems.append(path) }
        }
    }

    /// The files that may have changed unnoticed, with a folder in place of its files where possible.
    func unnoticed() -> [String] {
        if unnoticedItems.isEmpty { return [] }
        // What is mixed makes the folders around it mixed as well.
        var mixed = mixedFolders
        for folder in mixedFolders {
            var outer = Self.parent(of: folder)
            while !outer.isEmpty, mixed.insert(Array(outer)).inserted {
                outer = Self.parent(of: outer)
            }
        }
        var result: Set<[UInt8]> = []
        for item in unnoticedItems where !watch.isAbandoned {
            watch.step()
            var path = item[...]
            while true {
                let outer = Self.parent(of: path)
                if outer.isEmpty || mixed.contains(Array(outer)) { break }
                path = outer
            }
            result.insert(Array(path))
        }
        return result.map(text)
    }

    /// Empty for what is directly in "/".
    private static func parent(of path: some BidirectionalCollection<UInt8>) -> ArraySlice<UInt8> {
        path.lastIndex(of: slash).map { ArraySlice(path[..<$0]) } ?? []
    }

    private func isExcluded(_ path: [UInt8]) -> Bool {
        exclusions.contains { $0.matches(utf8: path) }
    }

    private func text(_ path: [UInt8]) -> String { String(decoding: path, as: UTF8.self) }
}
