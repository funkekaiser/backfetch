import Testing

@testable import BackfetchCore

struct BackupWatchTests {
    private let gigabyte: Int64 = 1_000_000_000

    private func progress(_ bytes: Int64) -> BackupMessage {
        .progress(
            .init(
                filesDone: 0, totalFiles: 1, bytesDone: bytes, totalBytes: 9,
                currentFiles: ["/a"]))
    }

    @Test func repeatedCountersDoNotHideAStall() {
        var watch = BackupWatch(now: .zero, floor: nil)
        watch.record(progress(1), now: .seconds(60))
        watch.record(progress(1), now: .seconds(3000))
        #expect(watch.reasonToStop(now: .seconds(3659), freeSpace: 0) == nil)
        let reason = watch.reasonToStop(now: .seconds(3660), freeSpace: 0)
        #expect(reason == "Nothing moved for 60 minutes while reading /a.")
    }

    @Test func anyMovementCounts() {
        var watch = BackupWatch(now: .zero, floor: nil)
        watch.record(progress(1), now: .seconds(3000))
        watch.record(progress(2), now: .seconds(6000))
        watch.record(.finished(path: "/b", change: .new), now: .seconds(9000))
        #expect(watch.reasonToStop(now: .seconds(12_000), freeSpace: 0) == nil)
    }

    @Test(arguments: [(100, 5), (6, 3), (2, 1)] as [(Int64, Int64)])
    func stopsBeforeDownloadsFillTheDisk(atStart: Int64, floor: Int64) {
        let watch = BackupWatch(now: .zero, floor: BackupWatch.floor(freeSpace: atStart * gigabyte))
        #expect(watch.reasonToStop(now: .zero, freeSpace: floor * gigabyte) == nil)
        #expect(watch.reasonToStop(now: .zero, freeSpace: floor * gigabyte - 1) != nil)
    }
}
