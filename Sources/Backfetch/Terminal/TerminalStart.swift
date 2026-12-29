import ArgumentParser
import BackfetchCore
import Foundation

/// The commands in Terminal.
enum TerminalStart {
    /// Runs one command and ends the program.
    static func run(_ arguments: [String]) -> Never {
        Task {
            do {
                var command = try BackfetchCommand.parseAsRoot(arguments)
                if var command = command as? any AsyncParsableCommand {
                    try await command.run()
                } else {
                    try command.run()
                }
                exit(EXIT_SUCCESS)
            } catch {
                // As the library does it, but with the paths as people know them. Help counts as an error too.
                let code = BackfetchCommand.exitCode(for: error)
                var message = BackfetchCommand.fullMessage(for: error)
                // The library knows only the words of its own errors, such as a wrong option.
                if code == .failure, !(error is ExitCode) {
                    message = "Error: \(Explanation(error).full)"
                }
                message = shown(message, home: Live.home)
                if !message.isEmpty { fputs("\(message)\n", code.isSuccess ? stdout : stderr) }
                exit(code.rawValue)
            }
        }
        dispatchMain()
    }
}

/// `backfetch`. Each command is a type of its own, listed here under `subcommands`.
struct BackfetchCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "backfetch",
        abstract: "Complete backups of this Mac, including files that are only in iCloud.",
        version: AppVersion.text,
        subcommands: [
            BackupCommand.self, StopCommand.self, StatusCommand.self, SnapshotsCommand.self,
            RestoreCommand.self,
        ])
}
