import ArgumentParser
import Foundation

/// The commands in Terminal.
enum TerminalStart {
    /// Runs one command and ends the program.
    static func run(_ arguments: [String]) -> Never {
        Task {
            await BackfetchCommand.main(arguments)
            exit(EXIT_SUCCESS)
        }
        dispatchMain()
    }
}

/// `backfetch`. Each command is a type of its own, listed here under `subcommands`.
struct BackfetchCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "backfetch",
        abstract: "Complete backups of this Mac, including files that are only in iCloud.",
        subcommands: [
            BackupCommand.self, StopCommand.self, StatusCommand.self, SnapshotsCommand.self,
            RestoreCommand.self,
        ])
}
