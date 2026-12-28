import Foundation

/// The background job and the app at login, as launchd knows them. The only place that calls `launchctl`.
///
/// It goes by the exit codes alone, because Apple does not promise that the text stays the same.
public struct LaunchJob: Sendable {
    /// The program in `Backfetch.app`.
    public var program: URL
    /// The user's `LaunchAgents` folder.
    public var folder: URL
    /// Apple's program.
    public var launchctl: URL

    static let jobLabel = "app.backfetch.job"
    static let loginLabel = "app.backfetch.login"
    private static let bundleID = "app.backfetch.Backfetch"
    /// How long launchd waits after a stop before it kills the job.
    private static let exitTimeOut = 60

    // The exit codes of launchctl.
    private static let noSuchProcess: Int32 = 3
    private static let inProgress: Int32 = 36
    private static let noSuchService: Int32 = 113

    /// Creates a value. Nothing is changed yet.
    public init(
        program: URL, folder: URL, launchctl: URL = URL(filePath: "/bin/launchctl")
    ) {
        self.program = program
        self.folder = folder
        self.launchctl = launchctl
    }

    /// Turns on the hourly backups and lets the app open at login. The job starts at once, and backs up if that
    /// is due. Would end a backup that is running, so see ``repair(store:)``.
    public func install() throws {
        try checkProgram()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Not loaded now, because the app is open already. launchd reads it at the next login.
        try loginPlist().write(to: file(Self.loginLabel), options: .atomic)
        try unload(Self.jobLabel)
        try jobPlist().write(to: file(Self.jobLabel), options: .atomic)
        let code = try run("bootstrap", domain, file(Self.jobLabel).path)
        guard code == 0 else { throw LaunchProblem.notTurnedOn(code) }
    }

    /// Installs the job again if something is wrong with it, for example because the app was moved. The app
    /// calls this when it opens. Changes nothing while a backup is running.
    ///
    /// - Returns: whether it was installed again.
    @discardableResult
    public func repair(store: JSONStore) throws -> Bool {
        if try isIntact() { return false }
        if try BackupLock.isHeld(in: store) { return false }
        try install()
        return true
    }

    /// Starts the job now. If it is running already, nothing happens.
    public func start() throws {
        let code = try run("kickstart", target(Self.jobLabel))
        guard code == 0 else { throw LaunchProblem.notStarted(code) }
    }

    /// Asks the running job to end. If it is not running, nothing happens.
    public func stop() throws {
        let code = try run("kill", "SIGTERM", target(Self.jobLabel))
        guard [0, Self.noSuchProcess, Self.noSuchService].contains(code) else {
            throw LaunchProblem.notStopped(code)
        }
    }

    /// Turns off the hourly backups and no longer opens the app at login. Stops a running backup.
    public func remove() throws {
        for label in [Self.jobLabel, Self.loginLabel] {
            // First the file. If the rest fails, it is off at the latest after the next login.
            guard unlink(file(label).path) == 0 || errno == ENOENT else {
                throw POSIXFailure("unlink")
            }
            try unload(label)
        }
    }

    private func isIntact() throws -> Bool {
        // A file that cannot be read is not what it should be either.
        let files = [Self.jobLabel, Self.loginLabel].map { try? Data(contentsOf: file($0)) }
        guard files == [try jobPlist(), try loginPlist()] else { return false }
        return try isLoaded(Self.jobLabel)
    }

    /// Without this, launchd would keep a path that is soon gone, and there would be no more backups.
    private func checkProgram() throws {
        let parts = program.pathComponents
        guard parts.suffix(4).first?.hasSuffix(".app") == true else { throw LaunchProblem.noApp }
        // macOS runs an app from such a place until it is moved out of the folder with the downloads.
        guard !parts.contains("AppTranslocation") else { throw LaunchProblem.notMoved }
    }

    // MARK: - Files

    private func file(_ label: String) -> URL { folder.appending(path: "\(label).plist") }

    func jobPlist() throws -> Data {
        try Self.plist(
            Self.jobLabel, [program.path, "run"],
            [
                // By the calendar, because launchd catches up on a time that the Mac has slept through.
                "StartCalendarInterval": ["Minute": 0],
                "StartOnMount": true,
                "ExitTimeOut": Self.exitTimeOut,
            ])
    }

    /// `open` leaves an app alone that runs already, for example because macOS has opened it again itself.
    func loginPlist() throws -> Data {
        let app = program.deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        return try Self.plist(Self.loginLabel, ["/usr/bin/open", "-g", app.path], [:])
    }

    private static func plist(
        _ label: String, _ arguments: [String], _ more: [String: Any]
    ) throws -> Data {
        let content: [String: Any] = [
            "Label": label,
            "ProgramArguments": arguments,
            // Means at login, and when the job is installed.
            "RunAtLoad": true,
            // Under this name macOS lists it in System Settings.
            "AssociatedBundleIdentifiers": [bundleID],
        ]
        return try PropertyListSerialization.data(
            fromPropertyList: content.merging(more) { _, new in new }, format: .xml, options: 0)
    }

    // MARK: - launchctl

    private var domain: String { "gui/\(getuid())" }

    private func target(_ label: String) -> String { "\(domain)/\(label)" }

    private func isLoaded(_ label: String) throws -> Bool {
        try run("print", target(label)) == 0
    }

    /// Returns once launchd no longer knows it, or a new one could not be loaded.
    private func unload(_ label: String) throws {
        let code = try run("bootout", target(label))
        guard [0, Self.noSuchProcess, Self.inProgress, Self.noSuchService].contains(code) else {
            throw LaunchProblem.notTurnedOff(code)
        }
        let limit = ContinuousClock.now + .seconds(Self.exitTimeOut + 10)
        while try isLoaded(label) {
            guard ContinuousClock.now < limit else { throw LaunchProblem.notTurnedOff(code) }
            Thread.sleep(forTimeInterval: 0.2)
        }
    }

    private func run(_ arguments: String...) throws -> Int32 {
        let process = Process()
        process.executableURL = launchctl
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
}

/// launchd did not do what we asked. The numbers are the exit codes of `launchctl`.
public enum LaunchProblem: Error, Equatable, CustomStringConvertible {
    /// The hourly backups are off.
    case notTurnedOn(Int32)
    /// The hourly backups may still be on.
    case notTurnedOff(Int32)
    /// No backup was started.
    case notStarted(Int32)
    /// The backup goes on.
    case notStopped(Int32)
    /// The program is not in an app.
    case noApp
    /// The app runs from a temporary place.
    case notMoved

    /// For the user.
    public var description: String {
        switch self {
        case .notTurnedOn(let code):
            "macOS did not let Backfetch turn on the hourly backups (launchctl \(code)). Open System Settings "
                + "> General > Login Items & Extensions, allow Backfetch to run in the background, and open "
                + "Backfetch again."
        case .notTurnedOff(let code):
            "macOS did not turn off the hourly backups (launchctl \(code)). Restart the Mac and try again."
        case .notStarted(let code):
            "macOS did not start the backup (launchctl \(code)). Open Backfetch and try again."
        case .notStopped(let code):
            "macOS did not stop the backup (launchctl \(code)). Try again."
        case .noApp:
            "This program is not in Backfetch.app, so macOS cannot start the backups with it."
        case .notMoved:
            "Move Backfetch into the Applications folder and open it from there. Otherwise macOS could not "
                + "find it for the hourly backups."
        }
    }
}
