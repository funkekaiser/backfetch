import BackfetchCore
import BackfetchEngine
import Foundation

/// The background job, and the only place that starts a ``BackupJob``.
enum JobStart {
    /// Makes one backup if somebody has asked for it or if it is time, and ends the program.
    ///
    /// - Parameter id: of the destination.
    static func run(_ id: UUID?) -> Never {
        // The next run notices that this one was cut short. What it has started is ended by launchd.
        let stop = StopSignal(limit: Live.stopLimit) { _exit(EXIT_FAILURE) }
        do {
            guard let id else { throw UnknownDestination() }
            try backUpIfNeeded(to: id, stop)
        } catch {
            fputs("\(Explanation(error).full)\n", stderr)
            exit(EXIT_FAILURE)
        }
        exit(EXIT_SUCCESS)
    }

    private static func backUpIfNeeded(to id: UUID, _ stop: StopSignal) throws {
        let backend = try Live.backend()
        do {
            try backUpIfNeeded(to: id, backend, stop)
        } catch {
            backend.live(id).note(.jobFailed(LogProblem(error)))
            throw error
        }
    }

    private static func backUpIfNeeded(
        to id: UUID, _ backend: LiveBackend, _ stop: StopSignal
    ) throws {
        let store = backend.live(id).store
        let wasRequested = try BackupRequest.take(from: store)
        guard try wasRequested || isDue(store) else { return }
        let hotspot = wasRequested ? nil : Live.hotspot()
        let job = BackupJob(installation: backend.installation, id: id)
        try Power.keepingAwake("Backfetch is backing up") {
            _ = try job.run(shouldStop: stop.reason, isOnHotspot: hotspot)
        }
    }

    private static func isDue(_ store: JSONStore) throws -> Bool {
        let status: Status?
        do {
            status = try store.read(Status.self, from: FileName.status)
        } catch is UnreadableFile {
            // The backup puts it aside. Until then it must not stop all backups.
            status = nil
        }
        return Schedule.isDue(now: .now, status: status)
    }
}
