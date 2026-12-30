import Foundation

/// On a busy Mac, macOS sometimes gives up connecting or removing a disk image. A disk that is not removed stays until the
/// next restart. So this tries three times.
package func patiently<T>(_ body: () throws -> T) throws -> T {
    for _ in 0..<2 {
        if let result = try? body() { return result }
        sleep(2)
    }
    return try body()
}

/// A disk in memory. Unlike an image in a file, macOS takes it for another disk.
package final class MemoryDisk: Sendable {
    /// Such as "/dev/disk9".
    package let device: String
    private let mountPoint: URL

    /// Mounts a new one at this folder, which it creates.
    package init(at mountPoint: URL, name: String = "Test") throws {
        self.mountPoint = mountPoint
        try FileManager.default.createDirectory(at: mountPoint, withIntermediateDirectories: true)
        device = try Self.attach(megabytes: 40)
        try output(of: "/sbin/newfs_hfs", ["-v", name, device])
        try mount()
    }

    deinit {
        // Together, even with force, macOS often says that the disk is busy.
        try? unmount()
        try? Self.detach(device)
    }

    package func mount() throws {
        try output(
            of: "/sbin/mount", ["-t", "hfs", "-o", "nobrowse", device, mountPoint.path])
    }

    package func unmount() throws { try output(of: "/sbin/umount", ["-f", mountPoint.path]) }

    /// Makes an empty one and returns its device.
    package static func attach(megabytes: Int) throws -> String {
        // In blocks of 512 bytes.
        let output = try patiently {
            try output(of: "/usr/bin/hdiutil", ["attach", "-nomount", "ram://\(megabytes * 2000)"])
        }
        guard let device = output.firstMatch(of: /\/dev\/disk\d+/) else {
            throw ProgramFailure(output)
        }
        return String(device.output)
    }

    package static func detach(_ device: String) throws {
        try patiently { _ = try output(of: "/usr/bin/hdiutil", ["detach", "-force", device]) }
    }
}
