import BackfetchCore
import Darwin
import Foundation
import IOKit

/// Finds folder destinations on the disks that are connected right now.
public enum Volumes {
    /// Where a folder destination is at the moment.
    public enum Location: Equatable, Sendable {
        /// The disk is connected. The folder itself may not exist yet.
        case here(path: String)
        /// The disk is not connected, or not mounted.
        case notConnected
    }

    /// Turns a folder that the user picked into a destination.
    ///
    /// - Parameter isForNewBackups: false if it is enough to read it.
    public static func destination(
        for folder: URL, isForNewBackups: Bool = true
    ) throws -> Destination.Folder {
        let path = try realPath(of: folder)
        let volume = try fileSystem(at: path)
        guard volume.isLocal else {
            throw VolumeProblem(
                "This folder is on a network drive. Choose a folder on a disk that is connected to "
                    + "this Mac, or set up the server with SFTP.")
        }
        guard !isForNewBackups || !volume.isReadOnly else {
            throw VolumeProblem(
                "Nothing can be saved here, because macOS can only read this disk. Choose another "
                    + "folder or disk.")
        }
        guard let uuid = uuid(of: volume) else {
            throw VolumeProblem(
                "This disk has no ID by which Backfetch could recognise it later. Choose another "
                    + "disk, or format this one with Disk Utility.")
        }
        guard
            let relative = try path.dropping(folder: realPath(of: URL(filePath: volume.mountPoint)))
        else {
            throw VolumeProblem(
                "Backfetch could not work out which disk this folder is on. Choose it again, or choose another one."
            )
        }
        return try Destination.Folder(volume: uuid, path: relative)
    }

    /// Refuses a backup folder on the disk of the home folder, for setup, also on another partition or in a disk
    /// image. If that disk fails, both are gone, and a backup inside a folder that is backed up would copy itself
    /// every time.
    public static func refuseDisk(ofHome home: URL, for folder: URL) throws {
        guard try disk(of: folder.path) != disk(of: home.path) else {
            throw VolumeProblem(
                "This folder is on the same disk as your files, so both would be lost together. Choose a "
                    + "folder on another disk.")
        }
    }

    /// Refuses a folder on the disk of another destination, also on another partition. If that is not mounted,
    /// this cannot tell: nearly always its disk is not connected, and then the folder is not on it.
    static func refuseDisk(
        ofOther other: Destination.Folder, for folder: URL
    ) throws {
        guard let volume = try mounted(other) else { return }
        guard try disk(of: folder.path) != disk(ofDevice: volume.device) else {
            throw VolumeProblem(
                "This folder is on the same disk as other backups of yours, so both would be lost together. Choose "
                    + "a folder on another disk.")
        }
    }

    /// The name of the disk with this folder, as Finder shows it.
    static func name(of folder: URL) -> String? {
        (try? folder.resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName
    }

    /// Refuses a backup folder in the home folder, for setup, even if a disk is mounted there: a backup would copy
    /// itself every time.
    static func refuseFolder(inHome home: URL, for folder: URL) throws {
        var homeInfo = stat()
        guard stat(home.path, &homeInfo) == 0 else { throw POSIXFailure("stat") }
        // Not by name, because the same folder can have several paths.
        var path = try realPath(of: folder)
        while path != "/" {
            var info = stat()
            guard stat(path, &info) == 0 else { throw POSIXFailure("stat") }
            guard info.st_dev != homeInfo.st_dev || info.st_ino != homeInfo.st_ino else {
                throw VolumeProblem(
                    "This folder is inside your home folder, which is backed up. Choose a folder outside it, on "
                        + "another disk.")
            }
            path = URL(filePath: path).deletingLastPathComponent().path
        }
    }

    /// Refuses a backup folder inside another backup, for setup: whoever deletes one of the two later can lose both. The
    /// top folder of a backup is not inside it, and creating the repository refuses that one.
    static func refuseFolder(inBackup folder: URL) throws {
        func isThere(_ path: String, _ kind: mode_t) -> Bool {
            var info = stat()
            return stat(path, &info) == 0 && info.st_mode & S_IFMT == kind
        }
        var path = try realPath(of: folder) as NSString
        while path != "/" {
            path = path.deletingLastPathComponent as NSString
            // What every restic repository has.
            if isThere("\(path)/config", S_IFREG),
                ["data", "keys", "snapshots"].allSatisfy({ isThere("\(path)/\($0)", S_IFDIR) })
            {
                let name = onOneLine(path.lastPathComponent)
                throw VolumeProblem(
                    "This folder is inside “\(name)”, which already contains backups. They were not changed. Choose a "
                        + "folder outside “\(name)”.")
            }
        }
    }

    /// The device that holds this folder in the end, such as "disk0". For a network drive, its address.
    private static func disk(of path: String) throws -> String {
        try disk(ofDevice: fileSystem(at: path).device)
    }

    private static func disk(ofDevice device: String) throws -> String {
        guard let match = device.prefixMatch(of: /\/dev\/(disk\d+)/) else { return device }
        var disk = String(match.1)
        // From an APFS container to its partition, and from there to the disk.
        var entry = IOServiceGetMatchingService(
            kIOMainPortDefault, IOBSDNameMatching(kIOMainPortDefault, 0, disk))
        while entry != 0 {
            func property(_ name: String) -> Any? {
                IORegistryEntryCreateCFProperty(entry, name as CFString, nil, 0)?
                    .takeRetainedValue()
            }
            if let name = property("BSD Name") as? String { disk = name }
            let connection = property("Protocol Characteristics") as? [String: Any]
            let image = connection?["Virtual Interface Location Path"] as? Data
            var parent: io_registry_entry_t = 0
            if IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) != 0 { parent = 0 }
            IOObjectRelease(entry)
            entry = parent
            if let image {
                IOObjectRelease(parent)
                return try self.disk(of: String(decoding: image.prefix { $0 != 0 }, as: UTF8.self))
            }
        }
        return disk
    }

    /// Looks for the disk among the mounted volumes, by UUID only. An empty folder left behind in
    /// `/Volumes` is not a mounted volume and therefore never found.
    public static func locate(_ folder: Destination.Folder) throws -> Location {
        guard let volume = try mounted(folder) else { return .notConnected }
        let path = URL(filePath: volume.mountPoint).appending(path: folder.path).path
        guard try isOnVolume(path, volume) else {
            throw VolumeProblem(
                "The backup folder is not on the backup disk at the moment, so Backfetch did nothing there. Check that "
                    + "the disk is connected. If the folder was replaced by a link, put the real folder back."
            )
        }
        return .here(path: path)
    }

    /// The volume of a folder destination, or nil if it is not mounted.
    private static func mounted(_ folder: Destination.Folder) throws -> FileSystem? {
        // Snapshots, which Time Machine mounts now and then, have the UUID of their disk. Network
        // drives are left out because one that does not answer could block us.
        let found = try mounted().filter {
            $0.isLocal && !$0.isSnapshot && uuid(of: $0) == folder.volume
        }
        guard found.count <= 1 else {
            throw VolumeProblem(
                "Two connected disks have the same ID, probably because one is a copy of the "
                    + "other. Disconnect the one that is not your backup disk.")
        }
        return found.first
    }

    /// Whether two folders are on the same volume, such as the startup disk.
    static func areOnSameVolume(_ first: String, _ second: String) throws -> Bool {
        try fileSystem(at: first).id.val == fileSystem(at: second).id.val
    }

    /// Whether two folders use the same free space. All volumes of one APFS container do, such as "disk3s1" and
    /// "disk3s5". Other partitions of the same disk are in another container.
    private static func shareSpace(_ first: String, _ second: String) throws -> Bool {
        func container(_ path: String) throws -> Substring {
            let device = try fileSystem(at: path).device
            return device.prefixMatch(of: /\/dev\/disk\d+/)?.output ?? device[...]
        }
        return try container(first) == container(second)
    }

    /// The free space where this folder is, or nil if that cannot be found out.
    static func space(at path: String) -> FullDisk.Space? {
        var info = statfs()
        guard statfs(path, &info) == 0 else { return nil }
        return .init(
            free: Int64(info.f_bavail) * Int64(info.f_bsize),
            size: Int64(info.f_blocks) * Int64(info.f_bsize))
    }

    /// The same for a restore. Nil also if it cannot be found out whether that is the disk of this Mac.
    static func spaceForRestore(at path: String) -> RestoreSpace? {
        guard let space = space(at: path),
            let isOnThisMac = try? shareSpace(path, NSHomeDirectory())
        else { return nil }
        return .init(free: space.free, isOnThisMac: isOnThisMac)
    }

    /// The size of all files in this folder that were written since then. The free space would not tell, because
    /// other programs change it as well. Two seconds earlier count too, because some file systems, such as HFS+
    /// and FAT, round the dates down.
    static func bytesWritten(to folder: String, since start: Date) -> Int64 {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let files = FileManager.default.enumerator(
            at: URL(filePath: folder), includingPropertiesForKeys: Array(keys))
        var sum: Int64 = 0
        while let file = files?.nextObject() as? URL {
            // A file that is gone by now takes no space.
            guard let values = try? file.resourceValues(forKeys: keys), let size = values.fileSize,
                let date = values.contentModificationDate, date >= start - 2
            else { continue }
            sum += Int64(size)
        }
        return sum
    }

    /// A mounted volume, as macOS lists it.
    struct FileSystem {
        var id: fsid_t
        var mountPoint: String
        var isLocal: Bool
        var isReadOnly: Bool
        var isSnapshot: Bool
        /// Such as "/dev/disk3s5", or the address of a network drive.
        var device: String
        /// Such as "apfs" or "smbfs".
        var type: String

        init(_ info: statfs) {
            id = info.f_fsid
            mountPoint = Self.text(info.f_mntonname)
            device = Self.text(info.f_mntfromname)
            type = Self.text(info.f_fstypename)
            isLocal = info.f_flags & UInt32(MNT_LOCAL) != 0
            isReadOnly = info.f_flags & UInt32(MNT_RDONLY) != 0
            isSnapshot = info.f_flags & UInt32(MNT_SNAPSHOT) != 0
        }

        private static func text(_ field: some Any) -> String {
            withUnsafeBytes(of: field) {
                String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
            }
        }
    }

    /// All volumes. Never waits for a server.
    static func mounted() throws -> [FileSystem] {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count >= 0 else { throw POSIXFailure("getfsstat") }
        // Room for disks that are connected between the two calls.
        var buffer = Array(repeating: statfs(), count: Int(count) + 16)
        let size = Int32(buffer.count * MemoryLayout<statfs>.stride)
        let filled = getfsstat(&buffer, size, MNT_NOWAIT)
        guard filled >= 0 else { throw POSIXFailure("getfsstat") }
        return buffer.prefix(Int(filled)).map(FileSystem.init)
    }

    private static func fileSystem(at path: String) throws -> FileSystem {
        var info = statfs()
        guard statfs(path, &info) == 0 else { throw POSIXFailure("statfs") }
        return FileSystem(info)
    }

    /// Whether `path`, or the part of it that exists, is on this volume. False if a link leads
    /// elsewhere, or if the disk was disconnected a moment ago.
    private static func isOnVolume(_ path: String, _ volume: FileSystem) throws -> Bool {
        var info = statfs()
        var link = stat()
        if statfs(path, &info) == 0 {
            return info.f_fsid.val == volume.id.val
        }
        guard errno == ENOENT, path != volume.mountPoint, path != "/" else {
            throw POSIXFailure("statfs")
        }
        // A link whose target is missing. The target could turn up anywhere.
        if lstat(path, &link) == 0 { return false }
        return try isOnVolume(URL(filePath: path).deletingLastPathComponent().path, volume)
    }

    /// Nil if it has none, or if it was ejected just now: the folder below it then answers, on the startup disk. That is
    /// why the same call also asks which volume answers.
    private static func uuid(of volume: FileSystem) -> UUID? {
        struct Answer {
            var length: UInt32 = 0
            var id = fsid_t()
            var uuid: uuid_t = UUID_NULL
        }
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_FSID)
        request.volattr = ATTR_VOL_INFO | attrgroup_t(ATTR_VOL_UUID)
        var answer = Answer()
        // Failure is an expected answer here: not every file system has a UUID.
        guard getattrlist(volume.mountPoint, &request, &answer, MemoryLayout<Answer>.size, 0) == 0,
            answer.length == MemoryLayout<Answer>.size, answer.id.val == volume.id.val
        else { return nil }
        let uuid = UUID(uuid: answer.uuid)
        return uuid == UUID(uuid: UUID_NULL) ? nil : uuid
    }

    /// The path without links. On the startup disk it starts with the real mount point,
    /// `/System/Volumes/Data`, which macOS otherwise hides.
    static func realPath(of folder: URL) throws -> String {
        let file = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard file >= 0 else { throw POSIXFailure("open") }
        defer { close(file) }
        var buffer = [UInt8](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(file, F_GETPATH_NOFIRMLINK, &buffer) == 0 else { throw POSIXFailure("fcntl") }
        return String(decoding: buffer.prefix { $0 != 0 }, as: UTF8.self)
    }
}

/// A disk or folder that cannot be used, with an explanation for the user.
public struct VolumeProblem: Error, Equatable, CustomStringConvertible {
    /// What is wrong and what to do about it.
    public var description: String

    init(_ description: String) { self.description = description }
}

extension String {
    /// The rest of an absolute path below `folder`, or nil if it is not below it.
    fileprivate func dropping(folder: String) -> String? {
        if self == folder { return "" }
        let start = folder + "/"
        return hasPrefix(start) ? String(dropFirst(start.count)) : nil
    }
}

private func == (left: (Int32, Int32), right: (Int32, Int32)) -> Bool {
    left.0 == right.0 && left.1 == right.1
}
