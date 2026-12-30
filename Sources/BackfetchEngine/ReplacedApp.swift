import BackfetchCore
import Darwin
import Foundation
import Security

/// The file of the running program was replaced or removed, usually by an update. macOS then no longer knows who the
/// program is, so the Keychain gives it no keys.
struct ReplacedApp: DetailedError, Equatable {
    /// From macOS.
    var status: OSStatus

    /// Nil if a running program, usually this one, still belongs to its file. It is fine if that was only moved.
    init?(program id: pid_t = getpid()) {
        var program: SecCode?
        let attributes = [kSecGuestAttributePid: id] as CFDictionary
        var status = SecCodeCopyGuestWithAttributes(nil, attributes, [], &program)
        if let program { status = SecCodeCheckValidity(program, [], nil) }
        let isRemoved = status == OSStatus(errSecErrnoBase) + ENOENT
        guard status == errSecCSStaticCodeChanged || isRemoved else { return nil }
        self.status = status
    }

    /// For the user.
    var description: String {
        "Backfetch was updated or removed while it was running, so it cannot go on. Your backups are safe. Quit Backfetch "
            + "and open it again, and the next backup starts by itself."
    }

    var details: String? {
        let words = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
        return "The check of the running program says: \(words) (\(status))"
    }
}
