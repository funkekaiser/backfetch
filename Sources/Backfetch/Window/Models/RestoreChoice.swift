import BackfetchCore
import Foundation
import Observation

/// What the restore window shows: first the question from which destination, if there are several, and then the
/// backups there. It never chooses one of several by itself.
@MainActor @Observable
final class RestoreChoice {
    /// The backups on the screen, or nil while the user has to choose.
    private(set) var model: RestoreModel?
    /// Whose backups these are. Nil for others than those of this Mac, and while the user has to choose.
    private(set) var source: DestinationModel?
    /// What was chosen in Finder, if the window was opened from there. Each destination is searched for it.
    private(set) var item: FinderItem?
    /// What is backed up, if known.
    @ObservationIgnored private var selection: Selection?
    @ObservationIgnored private let mac: any Mac

    /// - Parameters:
    ///   - model: only for pictures and tests, as is `source`.
    init(mac: any Mac, model: RestoreModel? = nil, source: DestinationModel? = nil) {
        self.mac = mac
        self.model = model
        self.source = source
    }

    /// Whether these are not the backups of this Mac.
    var isForOthers: Bool { model != nil && source == nil }

    var isRunning: Bool { model?.isRunning == true }

    /// Whether there is something to go back to, although the window may be closed.
    var hasWork: Bool { model.map { $0.work != .none } ?? false }

    /// Whether a restore has ended while its window was closed. Whoever has stopped it knows that.
    var hasUnseenResult: Bool {
        guard let model, model.isWindowClosed else { return false }
        switch model.work {
        case .done, .failed: return true
        case .none, .running, .stopped: return false
        }
    }

    /// Whether a restore runs or has a result that nobody has seen. Until then, nothing may take its place, because the
    /// result is nowhere else.
    var isOccupied: Bool { isRunning || hasUnseenResult }

    /// Whether that restore did not get everything.
    var hasUnseenProblem: Bool {
        guard hasUnseenResult else { return false }
        switch model?.work {
        case .done(.incomplete, _), .failed: return true
        case nil, .none?, .running, .done(.complete, _), .stopped: return false
        }
    }

    /// What the menu calls the way to the window. While that is closed, it says how the restore is.
    var menuTitle: String {
        guard let model, model.isWindowClosed else { return "Restore…" }
        return switch model.work {
        case .none: "Restore…"
        case .running: "Restore: still running…"
        case .done(.complete, _): "Restore: your files are back…"
        case .done(.incomplete, _): "Restore: files are missing or damaged…"
        case .stopped: "Restore: stopped…"
        case .failed: "Restore: ran into a problem…"
        }
    }

    /// Whether the window has something that cannot simply be opened again: a restore that is running or did not get
    /// everything, or backups for which the user has typed the recovery key.
    var isKept: Bool {
        guard let model else { return false }
        if source == nil || model.isChoosingPlace { return true }
        switch model.work {
        case .none, .done(.complete, _): return false
        case .running, .done, .stopped, .failed: return true
        }
    }

    // MARK: Opening the window

    /// Call it whenever the window opens.
    ///
    /// - Parameter destinations: all that there are. Only if it is just one, there is nothing to choose.
    func open(_ destinations: [DestinationModel]) {
        model?.isWindowClosed = false
        if model == nil, let only = destinations.first, destinations.count == 1 { choose(only) }
    }

    /// Shows earlier versions of this, unless ``isKept``.
    ///
    /// - Parameter selection: what is backed up, if known.
    func open(_ item: FinderItem, selection: Selection?, _ destinations: [DestinationModel]) {
        guard !isKept else { return }
        close()
        self.item = item
        self.selection = selection
        open(destinations)
    }

    /// Shows other backups than those of this Mac, until the window is closed. A restore that is still running, or
    /// whose result nobody has seen, stays there instead.
    func open(_ others: any StoredBackups) {
        guard !isOccupied else { return }
        close()
        model = RestoreModel(backups: others, mac: mac)
    }

    /// Begins afresh the next time, unless a restore is running. That also forgets the key of other backups.
    func close() {
        guard !isRunning else {
            model?.isWindowClosed = true
            return
        }
        model = nil
        source = nil
        item = nil
        selection = nil
    }

    // MARK: Choosing

    /// Not one that is being removed.
    func choose(_ destination: DestinationModel) {
        guard !isRunning, destination.switching != .removal else { return }
        model = RestoreModel(
            backups: destination.backend, mac: mac, item: item, selection: selection)
        source = destination
    }

    /// Goes back to the question, with the same item from Finder.
    func chooseAgain() {
        guard !isRunning else { return }
        model = nil
        source = nil
    }

    /// Call it when a destination is being removed or is no longer in the list.
    func forget(_ id: UUID) {
        if source?.id == id { chooseAgain() }
    }
}
