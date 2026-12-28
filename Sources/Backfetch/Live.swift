import BackfetchCore
import BackfetchEngine
import Foundation

/// Where the parts of Backfetch are on this Mac.
enum Live {
    /// What the app and the Terminal commands work with, for one place. Creates our folder if it is not there yet.
    static func backend(for place: Place = .first) throws -> LiveBackend {
        #if DEBUG
            // Never the real settings, not even by mistake.
            guard let test = TestSurroundings.current else { throw NoTestFolder() }
            return try test.backend(for: place)
        #else
            return try realBackend(for: place)
        #endif
    }

    /// The full path of the home folder.
    static var home: String {
        #if DEBUG
            if let test = TestSurroundings.current { return test.home }
        #endif
        return NSHomeDirectory()
    }

    private static func realBackend(for place: Place) throws -> LiveBackend {
        let app = Bundle.main.bundleURL
        return LiveBackend(
            place: place,
            store: try JSONStore(folder: .applicationSupportDirectory.appending(path: "Backfetch")),
            secrets: KeychainStore(),
            restic: app.appending(path: "Contents/Helpers/restic"),
            cacheDirectory: .cachesDirectory.appending(path: "Backfetch"),
            launchJob: LaunchJob(
                program: app.appending(path: "Contents/MacOS/Backfetch"),
                folder: .libraryDirectory.appending(path: "LaunchAgents")),
            home: home, confirmOwner: OwnerCheck.ask)
    }

    /// In how many seconds the job has to end after a stop. A little sooner than launchd would kill it.
    static var stopLimit: TimeInterval {
        #if DEBUG
            if let limit = TestSurroundings.current?.stopLimit { return limit }
        #endif
        return 55
    }
}

#if DEBUG
    /// Lets tests run the real program in a temporary folder, without the Keychain, launchd and Touch ID. Release builds do
    /// not contain it, and `scripts/build-app.sh` makes sure of that.
    struct TestSurroundings {
        var folder: URL
        var stopLimit: TimeInterval?

        static var current: TestSurroundings? {
            let environment = ProcessInfo.processInfo.environment
            return environment["BACKFETCH_TEST_FOLDER"].map {
                TestSurroundings(
                    folder: URL(filePath: $0),
                    stopLimit: environment["BACKFETCH_TEST_STOP_LIMIT"].flatMap(TimeInterval.init))
            }
        }

        var home: String { folder.appending(path: "home").path }

        func backend(for place: Place = .first) throws -> LiveBackend {
            let store = try JSONStore(folder: folder.appending(path: "Application Support"))
            return LiveBackend(
                place: place, store: store,
                secrets: TestSecrets(store: store), restic: folder.appending(path: "restic"),
                cacheDirectory: folder.appending(path: "cache"),
                launchJob: LaunchJob(
                    program: folder.appending(path: "Backfetch.app/Contents/MacOS/Backfetch"),
                    folder: folder.appending(path: "LaunchAgents"),
                    launchctl: folder.appending(path: "launchctl")),
                home: home, confirmOwner: {})
        }
    }

    /// A development build was started like the real app.
    private struct NoTestFolder: Error, CustomStringConvertible {
        var description: String {
            "This development build only works with BACKFETCH_TEST_FOLDER. For real backups, use “make app”."
        }
    }

    /// Keeps the made-up keys of a test in files, so that the test and the program have the same ones.
    private struct TestSecrets: SecretStore {
        var store: JSONStore

        func secret(for account: String) throws -> String? {
            try store.read(String.self, from: "test-\(account)")
        }
        func add(_ secret: String, for account: String) throws {
            guard try self.secret(for: account) == nil else { throw SecretExists(account: account) }
            try store.write(secret, to: "test-\(account)")
        }
        func remove(_ account: String) throws {
            guard try secret(for: account) != nil else { return }
            try FileManager.default.removeItem(at: store.folder.appending(path: "test-\(account)"))
        }
    }
#endif
