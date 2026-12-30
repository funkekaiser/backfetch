import BackfetchTestSupport
import Foundation
import Synchronization
import Testing

@testable import BackfetchCore
@testable import BackfetchEngine

/// What other programs can see of a running backup.
extension BackupJobTests {
    private func savedProgress() -> BackupProgress? {
        try? store.read(BackupProgress.self, from: FileName.progress)
    }

    @Test func eachPhaseIsReportedAndSaved() throws {
        try setUp()
        let phases = Mutex<[BackupProgress.Phase]>([])
        let store = store
        let status = try job.run(onProgress: { progress in
            guard progress.counters == nil else { return }
            phases.withLock { $0.append(progress.phase) }
            #expect(
                (try? store.read(BackupProgress.self, from: FileName.progress)) == progress)
        })
        #expect(status.lastAttempt?.outcome == .complete(vanished: []))
        #expect(phases.withLock { $0 } == [.preparing, .backingUp, .checking, .makingRoom])
        #expect(savedProgress() == nil)
    }

    @Test func theCountersOfResticAreSaved() throws {
        try setUp()
        try scratch.createSparseFile("source/big", gigabytes: 40)
        let seen = Mutex<BackupProgress?>(nil)
        let store = store
        let status = try job.run(shouldStop: {
            let progress = try? store.read(BackupProgress.self, from: FileName.progress)
            guard let progress, progress.counters != nil else { return nil }
            seen.withLock { $0 = progress }
            return "You stopped it."
        })
        #expect(status.lastAttempt?.outcome == .stopped)
        let progress = seen.withLock { $0 }
        #expect(progress?.phase == .backingUp && progress?.counters?.totalBytes ?? 0 > 0)
        #expect(savedProgress() == nil)
    }

    /// It is only for showing.
    @Test func aBackupWorksWithoutTheProgressFile() throws {
        try setUp()
        try FileManager.default.createDirectory(
            at: store.folder.appending(path: "progress.json/in the way"),
            withIntermediateDirectories: true)
        #expect(try job.run().lastAttempt?.outcome == .complete(vanished: []))
    }

    @Test func theFileIsWrittenAboutOnceASecond() throws {
        let store = try saved.createStore(of: id)
        let reported = Mutex(0)
        let report = ProgressReport(store: store) { _ in reported.withLock { $0 += 1 } }
        func counters(_ files: Int) -> BackupMessage.Progress {
            .init(filesDone: files, totalFiles: 9, bytesDone: 0, totalBytes: 0, currentFiles: [])
        }
        report.count(counters(1))
        #expect(savedProgress() == nil)
        report.enter(.backingUp)
        report.count(counters(2))
        #expect(savedProgress() == .init(phase: .backingUp))
        usleep(1_050_000)
        report.count(counters(3))
        #expect(savedProgress() == .init(phase: .backingUp, counters: counters(3)))
        report.enter(.checking)
        report.count(counters(4))
        #expect(savedProgress() == .init(phase: .checking))
        report.end()
        report.enter(.makingRoom)
        #expect(savedProgress() == nil)
        #expect(reported.withLock { $0 } == 4)
    }
}
