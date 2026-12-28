import BackfetchEngine
import Foundation

/// Where the parts of Backfetch are on this Mac.
enum Live {
    /// What the app and the Terminal commands work with. Creates our folder if it is not there yet.
    static func backend() throws -> LiveBackend {
        #if DEBUG
            if let test = TestSurroundings.current { return try test.backend() }
        #endif
        let app = Bundle.main.bundleURL
        return LiveBackend(
            store: try JSONStore(folder: .applicationSupportDirectory.appending(path: "Backfetch")),
            secrets: KeychainStore(),
            restic: app.appending(path: "Contents/Helpers/restic"),
            cacheDirectory: .cachesDirectory.appending(path: "Backfetch"),
            launchJob: LaunchJob(
                program: app.appending(path: "Contents/MacOS/Backfetch"),
                folder: .libraryDirectory.appending(path: "LaunchAgents")))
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
    /// Lets tests run the real program in a temporary folder, without the Keychain and launchd. Release builds do
    /// not contain it, and `scripts/build-app.sh` makes sure of that.
    private struct TestSurroundings {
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

        func backend() throws -> LiveBackend {
            LiveBackend(
                store: try JSONStore(folder: folder.appending(path: "Application Support")),
                secrets: TestSecrets(), restic: folder.appending(path: "restic"),
                cacheDirectory: folder.appending(path: "cache"),
                launchJob: LaunchJob(
                    program: folder.appending(path: "Backfetch.app/Contents/MacOS/Backfetch"),
                    folder: folder.appending(path: "LaunchAgents"),
                    launchctl: folder.appending(path: "launchctl")))
        }
    }

    /// Has only the password of the repositories in tests, and saves nothing.
    private struct TestSecrets: SecretStore {
        struct IsReadOnly: Error {}

        func secret(for account: String) -> String? {
            account == SecretName.recoveryKey ? "test-password" : nil
        }
        func add(_ secret: String, for account: String) throws { throw IsReadOnly() }
        func remove(_ account: String) throws { throw IsReadOnly() }
    }
#endif
