import BackfetchCore
import Darwin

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
