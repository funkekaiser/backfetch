import Darwin
import Foundation

/// Mounts and unmounts our volume with the system calls, which need no administrator.
///
/// `mount_nfs` cannot do it: the name of the server, which Finder shows in the sidebar, would be the address. The
/// arguments are described in `nfs/nfs.h`, but its constants are not visible in Swift.
enum NFSMount {
    /// In seconds. After this time without an answer, macOS begins to take the server for gone, and soon removes the volume.
    private static let limitWithoutServer: UInt32 = 5

    /// - Parameters:
    ///   - name: shown as the name of the server.
    ///   - port: where our server waits, on this Mac.
    ///   - root: how the server calls the top folder.
    ///   - folder: an empty one. Its name is the name of the volume.
    ///   - isHidden: whether Finder leaves it out.
    static func mount(
        name: String, port: UInt16, root: [UInt8], at folder: URL, isHidden: Bool
    ) throws {
        // macOS makes an address of it, in which these two have a meaning. Without this, only a part would be shown.
        let name = name.replacing("@", with: " at ").replacing("?", with: "")
        let flags = MNT_RDONLY | MNT_NOSUID | MNT_NODEV | (isHidden ? MNT_DONTBROWSE : 0)
        var parts: [Int: NFSWriter] = [:]
        func set(_ part: Int, _ write: (inout NFSWriter) -> Void) {
            var writer = NFSWriter()
            write(&writer)
            parts[part] = writer
        }
        // Programs that wait can be ended (1), "try later" is no alarm (8), and mounting gives up after seconds (17).
        // First which ones we set, then their values.
        let options: UInt32 = 1 << 1 | 1 << 8 | 1 << 17
        set(0) { $0.add(1, options, 1, options) }
        set(1) { $0.add(3) }
        // Locks stay on this Mac. Otherwise macOS looks for a server for them whenever it reads tags.
        set(11) { $0.add(2) }
        set(14) { $0.add(counted: "tcp".utf8) }
        set(15) { $0.add(UInt32(port)) }
        // One minute until macOS asks again. We always answer earlier.
        set(17) { $0.add(60, 0) }
        set(19) { $0.add(limitWithoutServer, 0) }
        set(20) { $0.add(counted: root) }
        // One place with one server that has one address, and the path "/".
        set(21) {
            $0.add(1, 1)
            $0.add(counted: name.utf8)
            $0.add(1)
            $0.add(counted: "127.0.0.1".utf8)
            $0.add(0, 0, 0)
        }
        set(22) { $0.add(UInt32(bitPattern: flags)) }
        set(23) { $0.add(counted: "\(name):/".utf8) }

        var body = NFSWriter()
        var isSet: UInt32 = 0
        for part in parts.keys.sorted() {
            isSet |= 1 << UInt32(part)
            if let writer = parts[part] { body.add(writer) }
        }
        var arguments = NFSWriter()
        // Version 88 of the arguments, their size with these 7 numbers, and which parts are set.
        arguments.add(
            88, UInt32(7 * 4 + body.bytes.count), 0, 2, isSet, 0, UInt32(body.bytes.count))
        arguments.add(body)
        var bytes = arguments.bytes
        guard Darwin.mount("nfs", folder.path, flags, &bytes) == 0 else {
            throw POSIXFailure("mount")
        }
    }

    /// Removes the volume, also while a program uses it. Nothing can be lost, because nobody can write to it.
    static func unmount(_ folder: URL) throws {
        guard isMounted(folder), Darwin.unmount(folder.path, MNT_FORCE) != 0 else { return }
        let failure = POSIXFailure("unmount")
        if isMounted(folder) { throw failure }
    }

    /// Never waits for the server.
    static func isMounted(_ folder: URL) -> Bool {
        let count = getfsstat(nil, 0, MNT_NOWAIT)
        guard count > 0 else { return false }
        var buffer = Array(repeating: statfs(), count: Int(count) + 16)
        let size = Int32(buffer.count * MemoryLayout<statfs>.stride)
        let filled = getfsstat(&buffer, size, MNT_NOWAIT)
        return buffer.prefix(Int(max(filled, 0))).contains {
            withUnsafeBytes(of: $0.f_mntonname) {
                $0.prefix { $0 != 0 }.elementsEqual(folder.path.utf8)
            }
        }
    }
}
