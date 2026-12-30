import ArgumentParser
import BackfetchCore
import BackfetchEngine
import Foundation

struct BackupCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "backup", abstract: "Start a backup to every location now.",
        discussion: "It runs in the background. See how it is going with “backfetch status”.")

    func run() async throws { try await forEachDestination(run) }

    private func run(_ destination: LiveDestination) async throws {
        // Not from the situation: with an unreadable status, only a new backup helps.
        if try BackupLock.isHeld(in: destination.store) {
            print("A backup is already running or waiting for its turn.")
            return
        }
        try await destination.backUpNow()
        print(
            "The backup starts now, in the background. If another one is running, it waits for its turn. See how it is "
                + "going with “backfetch status”."
        )
    }
}

struct StopCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "stop", abstract: "Stop all backups that are running or waiting.",
        discussion: "Backups that are stored already stay.")

    func run() async throws { try await forEachDestination(run) }

    private func run(_ destination: LiveDestination) async throws {
        guard try BackupLock.isHeld(in: destination.store) else {
            print("No backup is running.")
            return
        }
        try await destination.stop()
        print("The backup is being stopped. That can take up to a minute.")
    }
}

struct StatusCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "status", abstract: "Show how your backups are doing.")

    func run() async throws { try await forEachDestination(run) }

    private func run(_ destination: LiveDestination) async throws {
        let situation = try await destination.situation()
        print(situation.title(now: .now))
        print(shown(situation.details(now: .now), home: Live.home))
        if case .incomplete(let missed) = situation.status?.lastAttempt?.outcome {
            // More would push the rest off the screen.
            for item in missed.prefix(20) {
                let why = Explanation(item.explanation, details: item.details)
                print(shown("\(onOneLine(item.path)): \(why.full)", home: Live.home))
            }
            if missed.count > 20 { print("The window of Backfetch lists all \(missed.count).") }
        }
        if let details = situation.status?.details {
            print(shown("Details: \(details)", home: Live.home))
        }
        if situation.isDamaged { print("How to repair damaged backups: \(Status.repairGuide)") }
    }
}
