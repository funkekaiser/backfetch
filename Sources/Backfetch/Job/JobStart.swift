import BackfetchCore
import BackfetchEngine
import Foundation

/// The background job, and the only place that starts a ``BackupJob``.
enum JobStart {
    /// Makes one backup if somebody has asked for it or if it is time, and ends the program.
    static func run(_ place: Place) -> Never {
        // The next run notices that this one was cut short. What it has started is ended by launchd.
        let stop = StopSignal(limit: Live.stopLimit) { _exit(EXIT_FAILURE) }
        do {
            try backUpIfNeeded(to: place, stop)
        } catch {
            fputs("\(error)\n", stderr)
            exit(EXIT_FAILURE)
        }
        exit(EXIT_SUCCESS)
    }

    private static func backUpIfNeeded(to place: Place, _ stop: StopSignal) throws {
        let backend = try Live.backend(for: place)
        let wasRequested = try BackupRequest.take(from: backend.store)
        guard try wasRequested || isDue(backend.store) else { return }
        let job = BackupJob(
            store: backend.store, secrets: backend.secrets, restic: backend.restic,
            cacheDirectory: backend.cacheDirectory, home: backend.home, place: place)
        try Power.keepingAwake { _ = try job.run(shouldStop: stop.reason) }
    }

    private static func isDue(_ store: JSONStore) throws -> Bool {
        let status: Status?
        do {
            status = try store.read(Status.self, from: FileName.status)
        } catch is UnreadableFile {
            // The backup puts it aside. Until then it must not stop all backups.
            status = nil
        }
        return Schedule.isDue(now: .now, lastSnapshot: status?.lastSnapshot)
    }
}
