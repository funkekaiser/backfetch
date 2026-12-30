import BackfetchCore
import BackfetchEngine
import Foundation

/// Where the parts of Backfetch are on this Mac.
enum Live {
    /// What the app and the Terminal commands work with. Creates our folder if it is not there yet.
    static func backend() throws -> LiveBackend {
        #if DEBUG
            // Never the real settings, not even by mistake.
            guard let test = TestSurroundings.current else { throw NoTestFolder() }
            return try test.backend()
        #else
            return try realBackend()
        #endif
    }

    /// The full path of the home folder.
    static var home: String {
        #if DEBUG
            if let test = TestSurroundings.current { return test.home }
        #endif
        return NSHomeDirectory()
    }

    private static func realBackend() throws -> LiveBackend {
        let app = Bundle.main.bundleURL
        return LiveBackend(
            installation: Installation(
                root: try JSONStore(
                    folder: .applicationSupportDirectory.appending(path: "Backfetch")),
                secrets: KeychainStore(),
                restic: app.appending(path: "Contents/Helpers/restic"),
                cacheDirectory: .cachesDirectory.appending(path: "Backfetch"), home: home,
                version: AppVersion.number),
            launchJobs: LaunchJobs(
                program: app.appending(path: "Contents/MacOS/Backfetch"),
                folder: .libraryDirectory.appending(path: "LaunchAgents")),
            confirmOwner: { try await OwnerCheck.ask(to: .showKey) })
    }

    /// Asks the user before Terminal restores something: any program can start the command. Throws if they do not confirm.
    static func confirmRestore() async throws {
        #if DEBUG
            // Never a real question. A test can say what the answer is.
            if ProcessInfo.processInfo.environment["BACKFETCH_TEST_OWNER_REFUSES"] == "1" {
                throw OwnerNotConfirmed(.restore, reason: "refused by the test")
            }
        #else
            try await OwnerCheck.ask(to: .restore)
        #endif
    }

    /// Not in a development build, which would ask for permission to show them.
    static var showsNotifications: Bool {
        #if DEBUG
            return false
        #else
            return true
        #endif
    }

    /// Tells whether this Mac is online only through a hotspot.
    static func hotspot() -> @Sendable () -> Bool {
        #if DEBUG
            if TestSurroundings.current?.usesRealServices == false {
                let isOn = ProcessInfo.processInfo.environment["BACKFETCH_TEST_HOTSPOT"] == "1"
                return { isOn }
            }
        #endif
        return Hotspot().isInUse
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

        func backend() throws -> LiveBackend {
            try checkHome()
            let root = try JSONStore(folder: folder.appending(path: "Application Support"))
            return LiveBackend(
                installation: Installation(
                    root: root,
                    secrets: usesRealServices
                        ? KeychainStore(service: Self.tryOutName) : TestSecrets(store: root),
                    restic: folder.appending(path: "restic"),
                    cacheDirectory: folder.appending(path: "cache"), home: home),
                launchJobs: launchJobs, confirmOwner: {})
        }

        private var launchJobs: LaunchJobs {
            var jobs = LaunchJobs(
                program: folder.appending(path: "Backfetch.app/Contents/MacOS/Backfetch"),
                // Not the folder that launchd reads at login, so a forgotten try-out ends at the next logout.
                folder: folder.appending(path: "LaunchAgents"))
            if usesRealServices {
                jobs.name = Self.tryOutName
                jobs.environment = [
                    "BACKFETCH_TEST_FOLDER": folder.path, "BACKFETCH_TEST_REAL_SERVICES": "1",
                ]
            } else {
                jobs.launchctl = folder.appending(path: "launchctl")
            }
            return jobs
        }

        /// Refuses a "home" that is a link, or that is or contains the real home folder.
        private func checkHome() throws {
            var info = stat()
            // Then there is nothing to back up either.
            if lstat(home, &info) != 0, errno == ENOENT { return }
            guard let folder = realPath(folder.path), let made = realPath(home),
                let real = getpwuid(getuid()).flatMap({
                    realPath(String(cString: $0.pointee.pw_dir))
                }),
                isMadeUp(made, in: folder, realHome: real)
            else { throw NotMadeUp(path: home) }
        }

        /// All as real paths, without links.
        func isMadeUp(_ home: String, in folder: String, realHome: String) -> Bool {
            home == "\(folder)/home" && !"\(realHome)/".hasPrefix("\(home)/")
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
