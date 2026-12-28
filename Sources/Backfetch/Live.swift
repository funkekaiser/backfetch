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

    /// Not in a development build, which would ask for permission to show them.
    static var showsNotifications: Bool {
        #if DEBUG
            return false
        #else
            return true
        #endif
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
    /// Lets the real program run in a folder with made-up files, without Touch ID: tests with stand-ins for the
    /// Keychain and launchd, and `scripts/try-out.sh` with the real ones. Release builds do not contain it, and
    /// `scripts/build-app.sh` makes sure of that.
    struct TestSurroundings {
        /// For the real Keychain and launchd. Never the name of the normal app.
        static let tryOutName = "app.backfetch.try-out"

        var folder: URL
        var usesRealServices = false
        var stopLimit: TimeInterval?

        static var current: TestSurroundings? {
            let environment = ProcessInfo.processInfo.environment
            return environment["BACKFETCH_TEST_FOLDER"].map {
                TestSurroundings(
                    folder: URL(filePath: $0),
                    usesRealServices: environment["BACKFETCH_TEST_REAL_SERVICES"] == "1",
                    stopLimit: environment["BACKFETCH_TEST_STOP_LIMIT"].flatMap(TimeInterval.init))
            }
        }

        var home: String { folder.appending(path: "home").path }

        func backend(for place: Place = .first) throws -> LiveBackend {
            try checkHome()
            let store = try JSONStore(folder: folder.appending(path: "Application Support"))
            return LiveBackend(
                place: place, store: store,
                secrets: usesRealServices
                    ? KeychainStore(service: Self.tryOutName) : TestSecrets(store: store),
                restic: folder.appending(path: "restic"),
                cacheDirectory: folder.appending(path: "cache"),
                launchJob: launchJob, home: home, confirmOwner: {})
        }

        private var launchJob: LaunchJob {
            var job = LaunchJob(
                program: folder.appending(path: "Backfetch.app/Contents/MacOS/Backfetch"),
                // Not the folder that launchd reads at login, so a forgotten try-out ends at the next logout.
                folder: folder.appending(path: "LaunchAgents"))
            if usesRealServices {
                job.name = Self.tryOutName
                job.environment = [
                    "BACKFETCH_TEST_FOLDER": folder.path, "BACKFETCH_TEST_REAL_SERVICES": "1",
                ]
            } else {
                job.launchctl = folder.appending(path: "launchctl")
            }
            return job
        }

        /// Refuses a "home" that is a link, or that is or contains the real home folder.
        private func checkHome() throws {
            var info = stat()
            // Then there is nothing to back up either.
            if lstat(home, &info) != 0, errno == ENOENT { return }
            guard let folder = Self.realPath(folder.path), let made = Self.realPath(home),
                let real = getpwuid(getuid()).flatMap({
                    Self.realPath(String(cString: $0.pointee.pw_dir))
                }),
                isMadeUp(made, in: folder, realHome: real)
            else { throw NotMadeUp(path: home) }
        }

        /// All as real paths, without links.
        func isMadeUp(_ home: String, in folder: String, realHome: String) -> Bool {
            home == "\(folder)/home" && !"\(realHome)/".hasPrefix("\(home)/")
        }

        private static func realPath(_ path: String) -> String? {
            guard let real = realpath(path, nil) else { return nil }
            defer { free(real) }
            return String(cString: real)
        }
    }

    /// The files in the test folder could be real ones.
    struct NotMadeUp: Error, Equatable, CustomStringConvertible {
        var path: String
        var description: String {
            "“\(path)” is not a folder with made-up files, so this development build does not touch it."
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
