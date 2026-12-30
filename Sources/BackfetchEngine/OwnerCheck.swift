import BackfetchCore
import Foundation
import LocalAuthentication

/// Asks for Touch ID or the password of this Mac, so that nobody else can read the recovery key from the screen, and no
/// other program can get files out of the backups with our Terminal command.
public enum OwnerCheck {
    /// What the user has to confirm.
    public enum Purpose: Sendable {
        /// The recovery sheet in the app.
        case showKey
        /// `backfetch restore` in Terminal.
        case restore

        /// macOS puts "Backfetch is trying to" in front of it.
        var reason: String {
            switch self {
            case .showKey: "show your recovery key"
            case .restore: "restore files from your backups"
            }
        }
    }

    /// Returns once the user has confirmed, and throws ``OwnerNotConfirmed`` otherwise.
    @Sendable public static func ask(to purpose: Purpose) async throws {
        do {
            try await LAContext().evaluatePolicy(
                .deviceOwnerAuthentication, localizedReason: purpose.reason)
        } catch {
            throw OwnerNotConfirmed(purpose, reason: error.localizedDescription)
        }
    }
}

/// The user cancelled, or macOS could not ask.
public struct OwnerNotConfirmed: DetailedError, Equatable {
    var purpose: OwnerCheck.Purpose
    /// What macOS said.
    var reason: String

    /// Creates the error.
    public init(_ purpose: OwnerCheck.Purpose = .showKey, reason: String) {
        self.purpose = purpose
        self.reason = reason
    }

    /// For the user.
    public var description: String {
        switch purpose {
        case .showKey:
            "The recovery key is only shown after Touch ID or the password of this Mac. Try again to see it."
        case .restore:
            "Nothing was restored, because that needs Touch ID or the password of this Mac. Your backups were not "
                + "changed. Try again, or click “Restore…” in the Backfetch menu.\n\n\(OwnerCheck.withoutScreen)"
        }
    }

    /// What macOS said.
    public var details: String? { reason }
}

extension OwnerCheck {
    /// Where macOS cannot ask.
    public static let withoutScreen =
        "Over SSH, macOS probably cannot ask for them. Your recovery sheet says how to restore with restic instead."
}
