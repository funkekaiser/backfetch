import BackfetchCore
import Darwin
import Foundation
import Security

/// Tells our restic from another program in its place, before that gets a key.
///
/// The Keychain gives the recovery key to an app in which only `Contents/Helpers/restic` was exchanged, because the
/// program that asks for it is still ours.
struct ResticSignature: Sendable {
    /// What the program has to fulfil, in Apple's language for that.
    let requirement: String

    /// What restic has to fulfil for the app that is running now, or nil if that has no certificate: a development build,
    /// or a test. Only its signature decides, so nobody else can turn the check off.
    static func ofThisApp() throws -> ResticSignature? { try thisApp.get() }

    private static let thisApp = Result {
        let app = try copied { SecCodeCopySelf([], &$0) }
        let file = try copied { SecCodeCopyStaticCode(app, [], &$0) }
        let own = try copied { SecCodeCopyDesignatedRequirement(file, [], &$0) }
        // It was read from the file, which somebody can have exchanged. The running program has to fulfil it too.
        try check(SecCodeCheckValidity(app, [], own))
        let text = try copied { SecRequirementCopyString(own, [], &$0) }
        return requirement(forResticOf: text as String).map(ResticSignature.init)
    }

    /// From what macOS recognises our app by: one of our names, and a certificate or a team. restic has a name of its own
    /// and the same certificate, see `scripts/sign-app.sh`. Without a certificate, there is only a checksum.
    static func requirement(forResticOf app: String) -> String? {
        let name = /identifier "app\.backfetch\.[^"]*"/
        guard app.contains(name) else { return nil }
        return app.replacing(name, with: #"identifier "app.backfetch.restic""#)
    }

    /// Throws unless this is our restic and has not run yet.
    ///
    /// - Parameter id: of a child that was started suspended and that nobody has waited for, so that the ID is still its own.
    func check(_ id: pid_t) throws {
        let ours = try Self.copied {
            SecRequirementCreateWithString(requirement as CFString, [], &$0)
        }
        let attributes = [kSecGuestAttributePid: id] as CFDictionary
        let program = try Self.copied { SecCodeCopyGuestWithAttributes(nil, attributes, [], &$0) }
        try Self.check(SecCodeCheckValidity(program, [], ours))
        // Any program of the user can wake it. A false one could then leave a child that reads our keys, and turn itself
        // into the real restic. The time that it has used stays the same after that.
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(id, RUSAGE_INFO_V4, $0)
            }
        }
        guard result == 0, usage.ri_user_time == 0 else { throw ChangedApp(status: nil) }
    }

    private static func copied<T>(_ copy: (inout T?) -> OSStatus) throws -> T {
        var result: T?
        try check(copy(&result))
        guard let result else { throw ChangedApp(status: errSecCSInternalError) }
        return result
    }

    private static func check(_ status: OSStatus) throws {
        guard status != errSecSuccess else { return }
        // After an update, nothing is wrong with the new app.
        if let replaced = ReplacedApp() { throw replaced }
        throw ChangedApp(status: status)
    }
}

/// The app or the restic in it is not as it was signed.
struct ChangedApp: DetailedError, Equatable {
    /// From macOS. Nil if the program was already running.
    var status: OSStatus?

    /// For the user.
    var description: String {
        "A part of the Backfetch app was changed or is damaged, so Backfetch did not use it. Your backups were not "
            + "touched. Download Backfetch again and replace the app."
    }

    var details: String? {
        guard let status else { return "restic was already running before it was checked." }
        let words = SecCopyErrorMessageString(status, nil) as String? ?? "unknown error"
        return "The check of the signature says: \(words) (\(status))"
    }
}
