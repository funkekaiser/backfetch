import ArgumentParser
import BackfetchCore
import Foundation

struct BackupCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "backup", abstract: "Start a backup now.",
        discussion: "It runs in the background. See how it is going with “backfetch status”.")

    func run() async throws {
        let backend = try Live.backend()
        if case .running = try await backend.situation() {
            print("A backup is already running.")
            return
        }
        try await backend.backUpNow()
        print(
            "The backup starts now, in the background. See how it is going with “backfetch status”."
        )
    }
}

struct StopCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "stop", abstract: "Stop the backup that is running.",
        discussion: "Backups that are stored already stay.")

    func run() async throws {
        let backend = try Live.backend()
        guard case .running = try await backend.situation() else {
            print("No backup is running.")
            return
        }
        try await backend.stop()
        print("The backup is being stopped. That can take up to a minute.")
    }
}

struct StatusCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status", abstract: "Show how your backups are doing.")

    func run() async throws { print(try await Live.backend().situation().words(now: .now)) }
}
