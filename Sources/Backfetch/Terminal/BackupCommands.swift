import ArgumentParser
import BackfetchCore
import BackfetchEngine
import Foundation

struct BackupCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "backup", abstract: "Start a backup now.",
        discussion: "It runs in the background. See how it is going with “backfetch status”.")

    func run() async throws { try await forEachPlace(run) }

    private func run(_ backend: LiveBackend) async throws {
        // Not from the situation: with an unreadable status, only a new backup helps.
        if try BackupLock.isHeld(in: backend.store) {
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

    func run() async throws { try await forEachPlace(run) }

    private func run(_ backend: LiveBackend) async throws {
        guard try BackupLock.isHeld(in: backend.store) else {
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

    func run() async throws { try await forEachPlace(run) }

    private func run(_ backend: LiveBackend) async throws {
        let situation = try await backend.situation()
        print(situation.title(now: .now))
        print(shown(situation.details(now: .now), home: Live.home))
        if situation.isDamaged { print("How to repair damaged backups: \(Status.repairGuide)") }
    }
}
