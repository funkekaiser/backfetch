import BackfetchCore
import BackfetchTestSupport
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

    /// Under another name, a later version would not find the key of the backups any more. Never change them.
    @Test func theNamesOfTheSecretsStayTheSame() throws {
        let id = UUID()
        let store = InMemorySecretStore()
        let entries = store.entries(of: id)
        for account in [SecretName.recoveryKey, SecretName.s3KeyID, SecretName.s3Secret] {
            try entries.add("value of \(account)", for: account)
        }
        #expect(try store.secret(for: "recovery-key") == "value of recovery-key")
        for account in ["s3-access-key-id", "s3-secret-access-key"] {
            #expect(try store.secret(for: "\(account)-\(id.uuidString)") == "value of \(account)")
        }
    }

    @Test func theSecondPlaceForALoginHasNamesOfItsOwn() throws {
        let id = UUID()
        let store = InMemorySecretStore()
        try store.entries(of: id).add("old", for: SecretName.s3KeyID)
        try store.entries(of: id, isSecond: true).add("new", for: SecretName.s3KeyID)
        #expect(try store.secret(for: "s3-access-key-id-\(id.uuidString)-2") == "new")
        try store.removeLogin(of: id, isSecond: true)
        #expect(try store.secret(for: "s3-access-key-id-\(id.uuidString)-2") == nil)
        #expect(try store.secret(for: "s3-access-key-id-\(id.uuidString)") == "old")
    }

    /// The same for the files, whose contents are in `SavedFilesTests` of Core.
    @Test func theNamesOfTheSavedFilesStayTheSame() throws {
        let scratch = try Scratch()
        let id = UUID()
        let saved = SavedSettings(root: try JSONStore(folder: scratch.url))
        try saved.save(.init(host: "mac", selection: .init()))
        try saved.createStore(of: id).write(Status(), to: FileName.status)
        for path in ["config.json", "destinations/\(id.uuidString)/status.json"] {
            #expect(FileManager.default.fileExists(atPath: scratch.path(of: path)), "\(path)")
        }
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
