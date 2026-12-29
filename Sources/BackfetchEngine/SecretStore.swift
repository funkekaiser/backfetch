import Foundation
import Security
import Synchronization

/// Where the repository password and storage keys are kept.
public protocol SecretStore: Sendable {
    /// Returns the secret, or nil only if there certainly is none. Not being allowed to read it is
    /// an error: mistaking that for "none" could lead to a new password for an existing backup.
    func secret(for account: String) throws -> String?
    /// Saves a new secret. Throws ``SecretExists`` instead of replacing one, because overwriting a
    /// repository password can make the backup unreadable. To replace one, remove it first.
    func add(_ secret: String, for account: String) throws
    /// Removes a secret. It is fine if there is none.
    func remove(_ account: String) throws
}

/// There is a secret with this name already.
public struct SecretExists: Error, Equatable, CustomStringConvertible {
    /// The name.
    public var account: String

    /// Creates the error.
    public init(account: String) { self.account = account }

    /// For the user.
    public var description: String { "The keychain already has an entry \"\(account)\"." }
}

/// Keeps secrets in the user's login keychain, which stays on this Mac.
///
/// It never shows a prompt: a background job would wait for the answer without a time limit. If
/// macOS wants to ask, for example because the keychain is locked, the call fails instead.
public struct KeychainStore: SecretStore {
    /// Groups our entries in the keychain.
    let service: String

    /// Creates the store. Does not open the keychain yet. A try-out has a service of its own, so that it never
    /// touches the keys of the normal app.
    public init(service: String = "app.backfetch") { self.service = service }

    /// Looks up a secret.
    public func secret(for account: String) throws -> String? {
        var query = query(for: account)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = try Self.withoutPrompts {
            SecItemCopyMatching(query as CFDictionary, &result)
        }
        return try Self.secret(status: status, data: result as? Data)
    }

    /// Saves a new secret.
    public func add(_ secret: String, for account: String) throws {
        var item = query(for: account)
        item[kSecAttrLabel] = "Backfetch"
        item[kSecValueData] = Data(secret.utf8)
        let status = try Self.withoutPrompts { SecItemAdd(item as CFDictionary, nil) }
        if status == errSecDuplicateItem { throw SecretExists(account: account) }
        guard status == errSecSuccess else { throw KeychainFailure(status: status) }
    }

    /// Removes a secret.
    public func remove(_ account: String) throws {
        let query = query(for: account)
        let status = try Self.withoutPrompts { SecItemDelete(query as CFDictionary) }
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainFailure(status: status)
        }
    }

    /// Without `kSecUseDataProtectionKeychain` and `kSecAttrSynchronizable` this means the login
    /// keychain. The newer data protection keychain needs a provisioning profile.
    func query(for account: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
    }

    /// What the answer of the keychain means.
    static func secret(status: OSStatus, data: Data?) throws -> String? {
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainFailure(status: status) }
        guard let data, let secret = String(data: data, encoding: .utf8) else {
            throw KeychainFailure(status: errSecDecode)
        }
        return secret
    }

    private static let promptLock = Mutex(())

    /// The switch counts for the whole process, so it is put back afterwards.
    private static func withoutPrompts(_ body: () -> OSStatus) throws -> OSStatus {
        try promptLock.withLock { _ in
            let prompts: any PromptSwitch.Type = LoginKeychainPrompts.self
            var before: DarwinBoolean = true
            var status = prompts.get(&before)
            if status == errSecSuccess { status = prompts.set(false) }
            guard status == errSecSuccess else { throw KeychainFailure(status: status) }
            defer { _ = prompts.set(before.boolValue) }
            return body()
        }
    }
}

/// Apple has deprecated these calls together with the rest of the old keychain interface, but
/// offers no other way: `kSecUseAuthenticationUI` and `LAContext.interactionNotAllowed` only work
/// for the data protection keychain (see SecItem.h). Going through a protocol avoids the warning.
private protocol PromptSwitch {
    static func get(_ allowed: inout DarwinBoolean) -> OSStatus
    static func set(_ allowed: Bool) -> OSStatus
}

private enum LoginKeychainPrompts: PromptSwitch {
    @available(macOS, deprecated: 10.10)
    static func get(_ allowed: inout DarwinBoolean) -> OSStatus {
        SecKeychainGetUserInteractionAllowed(&allowed)
    }

    @available(macOS, deprecated: 10.10)
    static func set(_ allowed: Bool) -> OSStatus {
        SecKeychainSetUserInteractionAllowed(allowed)
    }
}

/// The keychain refused. Contains the error code, never the secret.
public struct KeychainFailure: Error, Equatable, CustomStringConvertible {
    /// The code from Apple's Security framework.
    public var status: OSStatus

    /// For the user and the log.
    public var description: String {
        switch status {
        case errSecInteractionNotAllowed, errSecInteractionRequired, errSecAuthFailed:
            """
            Backfetch cannot read the recovery key, because the keychain is locked or does not allow it \
            (\(status)). Enter the key again in Settings. If that does not work, restart the Mac and try again.
            """
        default:
            "The keychain reported: "
                + (SecCopyErrorMessageString(status, nil) as String? ?? "unknown error")
                + " (\(status)). If this stays, enter the recovery key again in Settings."
        }
    }
}
