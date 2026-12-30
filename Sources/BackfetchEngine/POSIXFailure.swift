import BackfetchCore
import Darwin

/// A failed system call.
struct POSIXFailure: DetailedError {
    /// The call that failed.
    var call: String
    /// The value of `errno` right after it.
    var code: Int32

    /// Records `errno`. Create it directly after the failed call.
    init(_ call: String) {
        code = errno
        self.call = call
    }

    /// For the user. Who knows more about what was tried says it in other words.
    var description: String {
        code == ENOSPC ? Explanation.fullMac : Explanation.unknownOnThisMac
    }

    /// The words of macOS.
    var words: String { "\(call): \(String(cString: strerror(code)))" }

    var details: String? { words }
}
