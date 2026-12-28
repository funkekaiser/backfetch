import BackfetchCore
import Foundation
import Synchronization

/// Passes on how far the backup has got, and keeps it in a file for other programs.
///
/// The file is thrown away after the run, so problems with it are ignored, and it is not flushed to the disk.
/// One that is left behind by a crash means nothing: whether a backup runs is known from ``BackupLock``.
final class ProgressReport: Sendable {
    private struct State {
        var phase = BackupProgress.Phase.preparing
        var lastWrite: ContinuousClock.Instant?
        var isOver = false
    }

    private let store: JSONStore
    private let onProgress: @Sendable (BackupProgress) -> Void
    private let state = Mutex(State())

    init(store: JSONStore, onProgress: @escaping @Sendable (BackupProgress) -> Void) {
        self.store = store
        self.onProgress = onProgress
    }

    func enter(_ phase: BackupProgress.Phase) {
        state.withLock {
            $0.phase = phase
            $0.lastWrite = nil
            report(BackupProgress(phase: phase), &$0)
        }
    }

    /// Takes restic's counters. They can still arrive when restic has ended, and are then ignored.
    func count(_ counters: BackupMessage.Progress) {
        state.withLock {
            guard $0.phase == .backingUp else { return }
            report(BackupProgress(phase: .backingUp, counters: counters), &$0)
        }
    }

    /// Removes the file.
    func end() {
        state.withLock {
            $0.isOver = true
            try? store.remove(FileName.progress)
        }
    }

    private func report(_ progress: BackupProgress, _ state: inout State) {
        if state.isOver { return }
        // restic reports several times a second.
        if state.lastWrite.map({ $0.duration(to: .now) >= .seconds(1) }) ?? true {
            state.lastWrite = .now
            try? store.write(progress, to: FileName.progress, isFlushed: false)
        }
        onProgress(progress)
    }
}
