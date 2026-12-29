import BackfetchCore
import Foundation
import Observation

/// "Browse Backups in Finder": shows the backups of a destination as a volume. The volumes stay until the user ejects
/// them, removes the destination or quits the app. With several destinations, the user chooses, as for restoring.
@MainActor @Observable
final class BrowseModel {
    /// What the window shows.
    enum Work: Equatable {
        /// The question from which destination.
        case choosing
        /// The volume is not there yet.
        case connecting
        case failed(BrowseProblem)
        /// They are in Finder, except for damaged ones.
        case someAreDamaged
        /// They are in Finder, so there is no need for a window.
        case done
    }

    private(set) var work: Work
    /// Whose backups these are. Nil while the user has to choose.
    private(set) var destination: DestinationModel?
    /// Those that were ejected in Finder are still in it, without a folder.
    @ObservationIgnored private var volumes: [UUID: any MountedBackups] = [:]
    @ObservationIgnored private var connecting: Task<Void, Never>?
    @ObservationIgnored private let mac: any Mac

    /// - Parameter work: only for pictures, as is `destination`.
    init(mac: any Mac, work: Work = .choosing, destination: DestinationModel? = nil) {
        self.mac = mac
        self.work = work
        self.destination = destination
    }

    // MARK: Opening

    /// Begins afresh, unless a volume is just being opened. ``work`` then says whether a window is needed.
    ///
    /// - Parameter destinations: all that there are. Only if it is just one, there is nothing to choose.
    func open(_ destinations: [DestinationModel]) {
        if work == .connecting { return }
        close()
        if let only = destinations.first, destinations.count == 1 { choose(only) }
    }

    func choose(_ destination: DestinationModel) {
        guard work != .connecting else { return }
        self.destination = destination
        if let folder = volumes[destination.id]?.folder {
            mac.openInFinder(folder)
            work = .done
            return
        }
        work = .connecting
        connecting = Task { await connect(destination) }
    }

    private func connect(_ destination: DestinationModel) async {
        do {
            let volume = try await destination.backend.mountBackups()
            // The user has not waited for it.
            if Task.isCancelled { return try await volume.stop() }
            volumes[destination.id] = volume
            if let folder = volume.folder { mac.openInFinder(folder) }
            work = volume.areSomeUnreadable ? .someAreDamaged : .done
        } catch {
            if Task.isCancelled { return }
            work = .failed(
                (error as? BrowseProblem) ?? BrowseProblem(mac.words(for: error)))
        }
    }

    /// Goes back to the question. Something that is just being opened no longer is.
    func close() {
        connecting?.cancel()
        connecting = nil
        work = .choosing
        destination = nil
    }

    // MARK: Ejecting

    /// Whether any backups are in Finder at the moment.
    var hasVolumes: Bool { volumes.values.contains { $0.folder != nil } }

    /// Before a destination is removed. Throws ``BackupsInUse``.
    func eject(_ id: UUID) async throws {
        if destination?.id == id { close() }
        try await volumes[id]?.eject()
        volumes[id] = nil
    }

    /// Before the app quits. Throws ``BackupsInUse`` for the first one that a program still uses.
    func ejectAll() async throws {
        close()
        for id in volumes.keys { try await eject(id) }
    }

    /// Also if programs still use them.
    func removeAll() async {
        close()
        // What macOS does not remove now goes once this program has ended.
        for volume in volumes.values { try? await volume.stop() }
        volumes = [:]
    }
}
