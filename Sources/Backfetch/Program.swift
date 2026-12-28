import BackfetchCore

/// Starts Backfetch. The one place that tells the three ways to start it apart.
///
/// `main` is not `async` on purpose: the window app would then run inside a task of the main actor, and nothing
/// else that waits for the main actor would ever get its turn.
@main
enum Program {
    @MainActor
    static func main() {
        switch Start(arguments: Array(CommandLine.arguments.dropFirst())) {
        case .window: WindowStart.run()
        case .job(let place): JobStart.run(place)
        case .terminal(let arguments): TerminalStart.run(arguments)
        }
    }
}

/// The three ways to start Backfetch.
enum Start: Equatable {
    /// From Finder or at login: the menu bar app.
    case window
    /// `run` or `run second`, from launchd: one backup to that place, without a user interface.
    case job(Place)
    /// `cli`, from the script named `backfetch`: a command in Terminal, with the arguments after `cli`.
    case terminal([String])

    /// - Parameter arguments: without the name of the program.
    init(arguments: [String]) {
        switch arguments.first {
        case "run": self = .job(arguments.dropFirst().first == "second" ? .second : .first)
        case "cli": self = .terminal(Array(arguments.dropFirst()))
        // macOS and Xcode add arguments of their own when they open an app.
        default: self = .window
        }
    }
}
