import BackfetchCore
import Foundation

/// The background job of one place and the app at login, as launchd knows them. The only place that calls `launchctl`.
///
/// It goes by the exit codes alone, because Apple does not promise that the text stays the same.
public struct LaunchJob: Sendable {
    /// The program in `Backfetch.app`.
    public var program: URL
    /// The user's `LaunchAgents` folder.
    public var folder: URL
    /// Apple's program.
    public var launchctl: URL
    /// The place whose backups this job makes. The app at login is the same for both.
    public var place: Place

    /// What the names of the jobs and of the app begin with. A try-out has its own, so that it never touches the
    /// jobs of the normal app.
    public var name = "app.backfetch"
    /// What the job gets as environment variables. Only a try-out needs that.
    public var environment: [String: String] = [:]

    /// The name of the job for launchd. Each place has its own, so that nothing done to one reaches the other.
    private var jobLabel: String {
        switch place {
        case .first: "\(name).job"
        case .second: "\(name).job.second"
        }
    }
    private var loginLabel: String { "\(name).login" }
    private var bundleID: String { "\(name).Backfetch" }
    /// How long launchd waits after a stop before it kills the job.
    private static let exitTimeOut = 60

    // The exit codes of launchctl.
    private static let noSuchProcess: Int32 = 3
    private static let inProgress: Int32 = 36
    private static let noSuchService: Int32 = 113

    /// Creates a value. Nothing is changed yet.
    public init(
        program: URL, folder: URL, launchctl: URL = URL(filePath: "/bin/launchctl"),
        place: Place = .first
    ) {
        self.program = program
        self.folder = folder
        self.launchctl = launchctl
        self.place = place
    }

    /// The same for one of the two places.
    func of(_ place: Place) -> LaunchJob {
        var job = self
        job.place = place
        return job
    }

    /// Turns on the hourly backups. The job starts at once, and backs up if that is due. Would end a backup that
    /// is running, so see ``repair(store:)``.
    public func install() throws {
        try checkProgram()
        try unload(jobLabel)
        try save(jobPlist(), jobLabel)
        let code = try run("bootstrap", domain, file(jobLabel).path)
        guard code == 0 else { throw LaunchProblem.notTurnedOn(code) }
    }

    /// Installs the job again if something is wrong with it, for example because the app was moved. Changes
    /// nothing while a backup is running, so it has to be called again and again.
    ///
    /// - Returns: whether it was installed again.
    @discardableResult
    public func repair(store: JSONStore) throws -> Bool {
        try checkProgram()
        if try isIntact() { return false }
        if try BackupLock.isHeld(in: store) { return false }
        try install()
        return true
    }

    /// Turns off the hourly backups. A backup that is running is stopped, and this waits for its end.
    public func remove() throws {
        // First the file, so that the job is gone after the next login at the latest.
        let file = Result { try removeFile(jobLabel) }
        try unload(jobLabel)
        try file.get()
    }

    /// Turns on or off that the app opens at login. The hourly backups do not depend on it.
    ///
    /// Only changes the file, because the app is open already. launchd reads it at the next login.
    public func setOpensAtLogin(_ isOn: Bool) throws {
        guard isOn else { return try removeFile(loginLabel) }
        let plist = try loginPlist()
        // macOS can tell the user about each new file.
        if (try? Data(contentsOf: file(loginLabel))) != plist {
            try save(plist, loginLabel)
        }
    }

    /// Starts the job now. If it is running already, nothing happens.
    public func start() throws {
        let code = try run("kickstart", target(jobLabel))
        guard code == 0 else { throw LaunchProblem.notStarted(code) }
    }

    /// Asks the running job to end. If it is not running, nothing happens.
    public func stop() throws {
        let code = try run("kill", "SIGTERM", target(jobLabel))
        guard [0, Self.noSuchProcess, Self.noSuchService].contains(code) else {
            throw LaunchProblem.notStopped(code)
        }
    }

    private func isIntact() throws -> Bool {
        // A file that cannot be read is not what it should be either.
        guard try (try? Data(contentsOf: file(jobLabel))) == jobPlist() else { return false }
        return try isLoaded(jobLabel)
    }

    /// Without this, launchd would keep a path that is soon gone, and there would be no more backups.
    func checkProgram() throws {
        let parts = program.pathComponents
        guard parts.suffix(4).first?.hasSuffix(".app") == true else { throw LaunchProblem.noApp }
        // macOS runs an app from such a place until it is moved out of the folder with the downloads.
        guard !parts.contains("AppTranslocation") else { throw LaunchProblem.notMoved }
        guard access(program.path, X_OK) == 0 else { throw LaunchProblem.moved }
    }

    // MARK: - Files

    private func file(_ label: String) -> URL { folder.appending(path: "\(label).plist") }

    private func save(_ plist: Data, _ label: String) throws {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try plist.write(to: file(label), options: .atomic)
        } catch {
            throw LaunchProblem.notSaved(error.localizedDescription)
        }
    }

    /// Whether the file is there with which launchd loads the job at every login.
    var hasFile: Bool { access(file(jobLabel).path, F_OK) == 0 }

    private func removeFile(_ label: String) throws {
        guard unlink(file(label).path) == 0 || errno == ENOENT else {
            throw LaunchProblem.notSaved(String(cString: strerror(errno)))
        }
    }

    func jobPlist() throws -> Data {
        var more: [String: Any] = [
            // By the calendar, because launchd catches up on a time that the Mac has slept through. The two
            // places half an hour apart, so that they seldom work at the same time.
            "StartCalendarInterval": ["Minute": place == .first ? 0 : 30],
            "StartOnMount": true,
            "ExitTimeOut": Self.exitTimeOut,
        ]
        if !environment.isEmpty { more["EnvironmentVariables"] = environment }
        return try plist(
            jobLabel, [program.path, "run"] + (place == .first ? [] : ["second"]), more)
    }

    /// `open` leaves an app alone that runs already, for example because macOS has opened it again itself. It
    /// gets the ID and not the path, so that it finds the app also after a move. The app then repairs the job.
    func loginPlist() throws -> Data {
        try plist(loginLabel, ["/usr/bin/open", "-g", "-b", bundleID], [:])
    }

    private func plist(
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
        try Tool.run(
            launchctl, arguments, environment: ProcessInfo.processInfo.environment,
            timeout: Double(Self.exitTimeOut + 30)
        ).code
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
    /// A file for launchd could not be changed, and why.
    case notSaved(String)
    /// The program is not in an app.
    case noApp
    /// The app runs from a temporary place.
    case notMoved
    /// The app is no longer where it was when it was opened.
    case moved

    /// For the user.
    public var description: String {
        switch self {
        case .notTurnedOn(let code):
            "macOS did not let Backfetch turn on the hourly backups (error \(code)). Open System Settings "
                + "> General > Login Items & Extensions, allow Backfetch to run in the background, and open "
                + "Backfetch again."
        case .notTurnedOff(let code):
            "macOS did not turn off the hourly backups (error \(code)). Restart the Mac and try again."
        case .notStarted(let code):
            "macOS did not start the backup (error \(code)). Open Backfetch and try again."
        case .notStopped(let code):
            "macOS did not stop the backup (error \(code)). Try again."
        case .notSaved(let reason):
            "Backfetch could not change the folder LaunchAgents in your Library folder, which macOS needs to "
                + "start the backups and to open Backfetch at login: \(reason)"
        case .noApp:
            "This program is not in Backfetch.app, so macOS cannot start the backups with it."
        case .notMoved:
            "Quit Backfetch, move it into the Applications folder, and open it from there. Otherwise macOS could "
                + "not find it for the hourly backups."
        case .moved:
            "Backfetch was moved, so macOS cannot start the backups. Quit Backfetch and open it again."
        }
    }
}
