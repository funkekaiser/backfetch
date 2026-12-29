import BackfetchCore
import Foundation

/// The background jobs and the app at login, as launchd knows them. The only code that calls `launchctl`.
///
/// Each destination has a job of its own, so that nothing done to one reaches another. They all start at the same time and
/// take turns, see ``BackupLock``.
///
/// It goes by the exit codes alone, because Apple does not promise that the text stays the same.
public struct LaunchJobs: Sendable {
    /// The program in `Backfetch.app`.
    public var program: URL
    /// The user's `LaunchAgents` folder.
    public var folder: URL
    /// Apple's program.
    public var launchctl: URL

    /// What the names of the jobs and of the app begin with. A try-out has its own, so that it never touches the
    /// jobs of the normal app.
    public var name = "app.backfetch"
    /// What the job gets as environment variables. Only a try-out needs that.
    public var environment: [String: String] = [:]

    /// The name of a job for launchd.
    private func label(_ id: UUID) -> String { "\(name).job.\(id.uuidString)" }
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
        program: URL, folder: URL, launchctl: URL = URL(filePath: "/bin/launchctl")
    ) {
        self.program = program
        self.folder = folder
        self.launchctl = launchctl
    }

    /// Turns on the hourly backups to a destination. The job starts at once, and backs up if that is due. Would end a
    /// backup that is running, so see ``repair(_:store:)``.
    func install(_ id: UUID) throws {
        try checkProgram()
        let label = label(id)
        try unload(label)
        try save(jobPlist(id), label)
        let code = try run("bootstrap", domain, file(label).path)
        guard code == 0 else { throw LaunchProblem.notTurnedOn(code) }
    }

    /// Installs the job again if something is wrong with it, for example because the app was moved. Changes
    /// nothing while a backup is running or waiting, so it has to be called again and again.
    ///
    /// - Parameter store: the folder of the destination.
    /// - Returns: whether it was installed again.
    @discardableResult
    func repair(_ id: UUID, store: JSONStore) throws -> Bool {
        try checkProgram()
        if try isIntact(id) { return false }
        if try BackupLock.isHeld(in: store) { return false }
        try install(id)
        return true
    }

    /// Turns off the hourly backups to a destination. A backup that is running is stopped, and this waits for its end.
    func remove(_ id: UUID) throws {
        // First the file, so that the job is gone after the next login at the latest.
        let file = Result { try removeFile(label(id)) }
        try unload(label(id))
        try file.get()
    }

    /// Removes the jobs that belong to no destination in the list, also those of older versions, which had other names.
    /// Each is tried, whatever goes wrong with the others.
    ///
    /// - Parameter listed: nil if the list cannot be read. Then only those of older versions go.
    func removeOthers(than listed: [UUID]?) throws {
        let kept = listed.map { Set($0.map(label)) }
        let results = try installed().map { label in
            Result {
                let isOld = UUID(uuidString: String(label.dropFirst("\(name).job.".count))) == nil
                if kept.map({ $0.contains(label) }) ?? !isOld { return }
                // The file last. It is all that tells the next try about the job.
                try unload(label)
                try removeFile(label)
            }
        }
        for result in results { try result.get() }
    }

    /// The names of all our jobs that launchd loads at login.
    private func installed() throws -> [String] {
        let files: [String]
        do {
            files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        }
        return files.filter { $0.hasSuffix(".plist") }.map { String($0.dropLast(".plist".count)) }
            .filter { $0 == "\(name).job" || $0.hasPrefix("\(name).job.") }
    }

    /// Turns on or off that the app opens at login. The hourly backups do not depend on it.
    ///
    /// Only changes the file, because the app is open already. launchd reads it at the next login.
    func setOpensAtLogin(_ isOn: Bool) throws {
        guard isOn else { return try removeFile(loginLabel) }
        let plist = try loginPlist()
        // macOS can tell the user about each new file.
        if (try? Data(contentsOf: file(loginLabel))) != plist {
            try save(plist, loginLabel)
        }
    }

    /// Starts a job now. If it is running already, nothing happens.
    func start(_ id: UUID) throws {
        let code = try run("kickstart", target(label(id)))
        guard code == 0 else { throw LaunchProblem.notStarted(code) }
    }

    /// Asks a running job to end. If it is not running, nothing happens.
    func stop(_ id: UUID) throws {
        let code = try run("kill", "SIGTERM", target(label(id)))
        guard [0, Self.noSuchProcess, Self.noSuchService].contains(code) else {
            throw LaunchProblem.notStopped(code)
        }
    }

    private func isIntact(_ id: UUID) throws -> Bool {
        // A file that cannot be read is not what it should be either.
        guard try (try? Data(contentsOf: file(label(id)))) == jobPlist(id) else { return false }
        return try isLoaded(label(id))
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

    private func removeFile(_ label: String) throws {
        guard unlink(file(label).path) == 0 || errno == ENOENT else {
            throw LaunchProblem.notSaved(String(cString: strerror(errno)))
        }
    }

    func jobPlist(_ id: UUID) throws -> Data {
        var more: [String: Any] = [
            // By the calendar, because launchd catches up on a time that the Mac has slept through.
            "StartCalendarInterval": ["Minute": 0],
            "StartOnMount": true,
            "ExitTimeOut": Self.exitTimeOut,
        ]
        if !environment.isEmpty { more["EnvironmentVariables"] = environment }
        return try plist(label(id), [program.path, "run", id.uuidString], more)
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
public enum LaunchProblem: DetailedError, Equatable {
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
        case .notTurnedOn:
            "The hourly backups could not be turned on. This often helps: Open System Settings "
                + "> General > Login Items & Extensions, allow Backfetch to run in the background, and open "
                + "Backfetch again."
        case .notTurnedOff:
            "macOS did not turn off the hourly backups. Restart the Mac and try again."
        case .notStarted:
            "macOS did not start the backup. This does not harm the backups you have. Open Backfetch and try again. If "
                + "that does not help, restart the Mac."
        case .notStopped:
            "macOS did not stop the backup, so it goes on. Try again. If that does not help, restart the Mac. This does "
                + "not harm the backups you have."
        case .notSaved:
            "Backfetch could not change the folder LaunchAgents in your Library folder, which macOS needs to "
                + "start the backups and to open Backfetch at login. Check that this Mac has free space, and try again."
        case .noApp:
            "This program is not in Backfetch.app, so macOS cannot start the backups with it."
        case .notMoved:
            "Quit Backfetch, move it into the Applications folder, and open it from there. Otherwise macOS could "
                + "not find it for the hourly backups."
        case .moved:
            "Backfetch was moved, so macOS cannot start the backups. Quit Backfetch and open it again."
        }
    }

    /// What `launchctl` or macOS said.
    public var details: String? {
        switch self {
        case .notTurnedOn(let code), .notTurnedOff(let code), .notStarted(let code),
            .notStopped(let code):
            "launchctl error \(code)"
        case .notSaved(let reason): reason
        case .noApp, .notMoved, .moved: nil
        }
    }
}
