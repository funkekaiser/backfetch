import BackfetchCore
import Foundation

/// Decides which of the backups that wait has the next turn, see ``PlaceInLine``. Each of them looks at the others by
/// itself: whoever waits holds the lock of its destination, and its status says when it had its last turn.
struct WaitingLine {
    /// About a minute, because ``BackupLock/inTurn(in:onWait:shouldStop:givesWay:_:)`` tries twice a second. Tries are
    /// counted and not seconds, because all backups have slept as long as the Mac.
    static let patience = 120

    let saved: SavedSettings
    /// The destination of the backup that asks.
    let id: UUID
    /// How often to let the same other backup go first. One that hangs or is suspended does not take its turn, and must
    /// not hold up the others for ever.
    let patience: Int
    /// How often each of the others was let go first.
    private var tries: [UUID: Int] = [:]

    init(saved: SavedSettings, id: UUID, patience: Int = Self.patience) {
        self.saved = saved
        self.id = id
        self.patience = patience
    }

    /// Whether another backup that waits comes first. Only asked while we hold the turn, so nobody else is running.
    ///
    /// Whatever cannot be read never stops a backup: without a list of the others, or without knowing whether one of
    /// them waits, nobody comes first.
    mutating func givesWay(now: Date) -> Bool {
        let own = place(of: id, now: now)
        let first = ((try? saved.folders()) ?? [])
            .filter { $0 != id && tries[$0, default: 0] < patience }
            .filter { (try? BackupLock.isHeld(in: saved.store(of: $0))) == true }
            .map { place(of: $0, now: now) }
            .min()
        guard let first, first < own else { return false }
        tries[first.id, default: 0] += 1
        return true
    }

    private func place(of id: UUID, now: Date) -> PlaceInLine {
        let status = try? saved.store(of: id).read(Status.self, from: FileName.status)
        return PlaceInLine(id: id, status: status, now: now)
    }
}
