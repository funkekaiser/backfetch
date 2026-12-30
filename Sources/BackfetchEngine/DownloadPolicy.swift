import BackfetchCore
import Darwin

/// Whether reading an iCloud-only file downloads it. macOS keeps one setting per process, which
/// child processes inherit, and one per thread, which wins and is not inherited.
public enum DownloadPolicy {
    /// Lets this process, and every process it starts from now on, download iCloud-only files.
    ///
    /// Background jobs may not do that by default: reading such a file fails with `EDEADLK`.
    public static func allowDownloads() throws {
        try set(IOPOL_MATERIALIZE_DATALESS_FILES_ON, scope: IOPOL_SCOPE_PROCESS)
    }

    /// Runs `body` so that looking at files never downloads anything. Not for async code: `body`
    /// must stay on this thread.
    public static func withoutDownloads<T>(_ body: () throws -> T) throws -> T {
        let previous = getiopolicy_np(type, IOPOL_SCOPE_THREAD)
        guard previous >= 0 else { throw POSIXFailure("getiopolicy_np") }
        try set(IOPOL_MATERIALIZE_DATALESS_FILES_OFF, scope: IOPOL_SCOPE_THREAD)
        // Threads are reused, so leaving this on would affect unrelated code later.
        defer { _ = setiopolicy_np(type, IOPOL_SCOPE_THREAD, previous) }
        return try body()
    }

    private static let type = IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES

    private static func set(_ policy: Int32, scope: Int32) throws {
        guard setiopolicy_np(type, scope, policy) == 0 else {
            throw POSIXFailure("setiopolicy_np")
        }
    }
}

/// A failed system call.
public struct POSIXFailure: DetailedError {
    /// The call that failed.
    public var call: String
    /// The value of `errno` right after it.
    public var code: Int32

    /// Records `errno`. Create it directly after the failed call.
    public init(_ call: String) {
        code = errno
        self.call = call
    }

    /// For the user. Who knows more about what was tried says it in other words.
    public var description: String {
        code == ENOSPC ? Explanation.fullMac : Explanation.unknownOnThisMac
    }

    /// The words of macOS.
    public var words: String { "\(call): \(String(cString: strerror(code)))" }

    /// The same.
    public var details: String? { words }
}
