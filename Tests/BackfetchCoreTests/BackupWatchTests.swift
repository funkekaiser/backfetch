import Testing

@testable import BackfetchCore

struct BackupWatchTests {
    private func progress(_ bytes: Int64) -> BackupMessage {
        .progress(
            .init(
                filesDone: 0, totalFiles: 1, bytesDone: bytes, totalBytes: 9,
                currentFiles: ["/a"]))
    }

    @Test func repeatedCountersDoNotHideAStall() {
        var watch = BackupWatch(now: .zero, isDownloading: false)
        watch.record(progress(1), now: .seconds(60))
        watch.record(progress(1), now: .seconds(3000))
        #expect(watch.reasonToStop(now: .seconds(3659), freeSpace: 0) == nil)
        let reason = watch.reasonToStop(now: .seconds(3660), freeSpace: 0)
        #expect(
            reason?.hasPrefix("The backup stood still for 60 minutes while reading /a,") == true)
    }

    @Test func anyMovementCounts() {
        var watch = BackupWatch(now: .zero, isDownloading: false)
        watch.record(progress(1), now: .seconds(3000))
        watch.record(progress(2), now: .seconds(6000))
        watch.record(.finished(path: "/b", change: .new), now: .seconds(9000))
        #expect(watch.reasonToStop(now: .seconds(12_000), freeSpace: 0) == nil)
    }

    @Test func stopsBeforeDownloadsFillTheDisk() {
        let watch = BackupWatch(now: .zero, isDownloading: true)
        #expect(watch.reasonToStop(now: .zero, freeSpace: 2_000_000_000) == nil)
        #expect(watch.reasonToStop(now: .zero, freeSpace: 1_999_999_999) != nil)
    }

    @Test func stopsBeforeTheBackupDiskIsFull() {
        let watch = BackupWatch(now: .zero, isDownloading: false)
        func reason(_ free: Int64) -> String? {
            watch.reasonToStop(
                now: .zero, freeSpace: 0, backupDisk: .init(free: free, size: 1000))
        }
        #expect(reason(20) == nil)
        #expect(reason(19) == FullDisk.backupDisk.explanation)
    }
}
