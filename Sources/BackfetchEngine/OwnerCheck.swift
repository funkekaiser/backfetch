import BackfetchCore
import Foundation
import LocalAuthentication

/// Asks for Touch ID or the password of this Mac, so that nobody else can read the recovery key from the screen.
public enum OwnerCheck {
    /// Returns once the user has confirmed, and throws ``OwnerNotConfirmed`` otherwise.
    @Sendable public static func ask() async throws {
        do {
            // macOS puts "Backfetch is trying to" in front of the reason.
            try await LAContext().evaluatePolicy(
                .deviceOwnerAuthentication, localizedReason: "show your recovery key")
        } catch {
            throw OwnerNotConfirmed(reason: error.localizedDescription)
        }
    }
}

/// The user cancelled, or macOS could not ask.
struct OwnerNotConfirmed: DetailedError, Equatable {
    /// What macOS said.
    var reason: String
    /// For the user.
    var description: String {
        "The recovery key is only shown after Touch ID or the password of this Mac. Try again to see it."
    }

    var details: String? { reason }
}
