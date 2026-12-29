import Foundation
import Security
import Synchronization
import Testing

@testable import BackfetchEngine

/// Stands in for the keychain in tests.
final class InMemorySecretStore: SecretStore {
    private let secrets = Mutex<[String: String]>([:])

    func secret(for account: String) throws -> String? { secrets.withLock { $0[account] } }

    func add(_ secret: String, for account: String) throws {
        try secrets.withLock {
            guard $0[account] == nil else { throw SecretExists(account: account) }
            $0[account] = secret
        }
    }

    func remove(_ account: String) throws { secrets.withLock { $0[account] = nil } }
}

/// None of these call the keychain: that could prompt the user. Only what we make of its answers
/// is tested here.
struct SecretStoreTests {
    @Test func theInMemoryStoreNeverReplacesASecret() throws {
        let store = InMemorySecretStore()
        #expect(try store.secret(for: "a") == nil)
        try store.add("first", for: "a")
        #expect(throws: SecretExists(account: "a")) { try store.add("second", for: "a") }
        #expect(try store.secret(for: "a") == "first")
        try store.remove("a")
        try store.remove("a")
        #expect(try store.secret(for: "a") == nil)
    }

    @Test func onlyNotFoundMeansThatThereIsNoSecret() throws {
        #expect(try KeychainStore.secret(status: errSecItemNotFound, data: nil) == nil)
        #expect(try KeychainStore.secret(status: errSecSuccess, data: Data("ü".utf8)) == "ü")
        for status in [errSecInteractionNotAllowed, errSecAuthFailed, errSecNotAvailable] {
            #expect(throws: KeychainFailure(status: status)) {
                try KeychainStore.secret(status: status, data: nil)
            }
        }
    }

    @Test(arguments: [nil, Data([0xFF])])
    func anUnusableAnswerIsAnError(data: Data?) {
        #expect(throws: KeychainFailure(status: errSecDecode)) {
            try KeychainStore.secret(status: errSecSuccess, data: data)
        }
    }

    @Test func looksOnlyForOurOwnEntryAndNeverSyncs() {
        let query = KeychainStore().query(for: "a")
        #expect(query[kSecAttrService] as? String == "app.backfetch")
        #expect(query[kSecAttrAccount] as? String == "a")
        #expect(query[kSecAttrSynchronizable] == nil)
        let other = KeychainStore(service: "app.backfetch.other").query(for: "a")
        #expect(other[kSecAttrService] as? String == "app.backfetch.other")
    }

    @Test func failuresSayWhatToDo() {
        let locked = KeychainFailure(status: errSecInteractionNotAllowed).description
        #expect(locked.contains("enter the key again in Settings."))
        // A locked keychain refuses the new one as well.
        #expect(locked.contains("restart the Mac"))
        let missing = KeychainFailure(status: errSecNoDefaultKeychain)
        #expect(missing.details?.contains("-25307") == true)
        #expect(!missing.description.contains("-25307"))
        let login = KeychainFailure(
            status: errSecInteractionNotAllowed, attempt: .readLogin
        ).description
        #expect(login.contains("access keys") && !login.contains("recovery"))
    }
}
