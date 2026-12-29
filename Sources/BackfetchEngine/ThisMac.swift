import Darwin
import Foundation

/// Who makes the backups. A repository belongs to one user account on one Mac.
public enum ThisMac {
    /// The hardware ID of this Mac and the number of the user account. For ``BackupSettings/host``.
    public static func id() throws -> String {
        var bytes = uuid_t(0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
        var limit = timespec(tv_sec: 5, tv_nsec: 0)
        let result = withUnsafeMutableBytes(of: &bytes) {
            gethostuuid($0.bindMemory(to: UInt8.self).baseAddress, &limit)
        }
        guard result == 0 else { throw POSIXFailure("gethostuuid") }
        return "\(UUID(uuid: bytes).uuidString)-\(getuid())"
    }
}
