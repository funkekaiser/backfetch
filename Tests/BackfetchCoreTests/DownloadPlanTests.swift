import Testing

@testable import BackfetchCore

/// There are 13 GB free and 3 GB of them have to stay, so downloads may use 8.5 GB.
struct DownloadPlanTests {
    private let modified = FileState.Timestamp(seconds: 1_790_000_000, nanoseconds: 123_456_789)

    private func file(_ path: String, _ megabytes: Int64) -> ICloudFile {
        ICloudFile(
            path: path,
            state: FileState(
                size: megabytes * 1_000_000, modified: modified, changed: modified,
                isRegularFile: true,
                isICloudOnly: true, inode: 7))
    }

    private func plan(_ files: [ICloudFile], freeGigabytes: Int64 = 13) -> DownloadPlan {
        DownloadPlan(files: files, freeSpace: freeGigabytes * 1_000_000_000)
    }

    /// The file as `restic ls --json` shows it.
    private func saved(
        _ path: String, _ megabytes: Int64, time: String = "2026-09-21T16:13:20.123456789+02:00",
        inode: Int = 7
    ) throws -> SnapshotFile {
        try #require(
            SnapshotFile(
                line: #"{"type":"file","path":"\#(path)","size":\#(megabytes * 1_000_000),"#
                    + #""mtime":"\#(time)","inode":\#(inode)}"#))
    }

    @Test func aFileThatIsTooLargeIsLeftOutAndNamed() {
        let plan = plan([file("/small", 10), file("/fits", 8_500), file("/large", 8_501)])
        #expect(plan.leftOut.map(\.path) == ["/large"])
        #expect(
            plan.leftOut.first?.reason
                == "It is only in iCloud and has to be downloaded for the backup, which needs 8.5 GB "
                + "of space. This Mac has 13 GB free, and the backup may use 8.5 GB of that. Free up "
                + "some space.")
        #expect(plan.hasDownloads)
    }

    /// restic reads two at a time, and a third may still have to be evicted.
    @Test func theLargestThreeMustFitTogether() {
        #expect(plan([file("/a", 4000), file("/b", 3000), file("/c", 1500)]).leftOut.isEmpty)
        let tooMuch = plan([
            file("/a", 4000), file("/b", 3000), file("/c", 1501), file("/d", 1500),
        ])
        #expect(tooMuch.leftOut.map(\.path) == ["/a"])
        #expect(tooMuch.leftOut.first?.reason.contains("together with the other large") == true)
    }

    /// They are evicted one by one, so any number can follow.
    @Test func manyFilesNeedNotFitAtOnce() {
        let plan = plan((0..<100).map { file("/\($0)", 2000) })
        #expect(plan.leftOut.isEmpty && plan.filesToLookUp.isEmpty)
    }

    /// Otherwise a file could wait for ever for others that are not downloaded at all.
    @Test func unchangedFilesTakeNoSpace() throws {
        var plan = plan([file("/a", 4000), file("/b", 4000), file("/c", 8000), file("/d", 400)])
        #expect(plan.filesToLookUp.map(\.path) == ["/c", "/a", "/b"])
        plan.skipUnchanged(since: [try saved("/a", 4000), try saved("/b", 4000)])
        #expect(plan.leftOut.isEmpty)
    }

    @Test func whatResticWouldReadAgainIsNotUnchanged() throws {
        for other in [
            try saved("/a", 9001), try saved("/b", 9000), try saved("/a", 9000, inode: 8),
            try saved("/a", 9000, time: "2026-09-21T16:13:20.123456788+02:00"),
            try saved("/a", 9000, time: "2026-09-21T14:13:20Z"),
        ] {
            var plan = plan([file("/a", 9000)])
            plan.skipUnchanged(since: [other])
            #expect(plan.leftOut.count == 1, "\(other)")
        }
        var plan = plan([file("/a", 9000)])
        plan.skipUnchanged(since: [try saved("/a", 9000)])
        #expect(plan.leftOut.isEmpty && !plan.hasDownloads)
    }

    @Test func theSpellingOfUmlautsCounts() throws {
        var plan = plan([file("/\u{fc}", 9000)])
        plan.skipUnchanged(since: [try saved("/u\u{308}", 9000)])
        #expect(plan.leftOut.count == 1)
        plan.skipUnchanged(since: [try saved("/\u{fc}", 9000)])
        #expect(plan.leftOut.isEmpty)
    }

    @Test(arguments: [2, 1] as [Int64])
    func belowTheFloorNothingIsDownloaded(freeGigabytes: Int64) {
        let plan = plan([file("/a", 1), file("/empty", 0)], freeGigabytes: freeGigabytes)
        #expect(plan.leftOut.map(\.path) == ["/a"])
        // The empty file needs no space.
        #expect(!plan.hasDownloads)
        #expect(DownloadPlan(files: [], freeSpace: 1).hasDownloads == false)
    }

    /// Free space that cannot be measured counts as endless.
    @Test func copesWithVeryLargeNumbers() {
        let huge = ICloudFile(
            path: "/a",
            state: FileState(
                size: .max, modified: modified, changed: modified, isRegularFile: true,
                isICloudOnly: true, inode: 1))
        let plan = DownloadPlan(
            files: [huge, huge, huge, file("/b", 9000)], freeSpace: .max)
        #expect(plan.leftOut.count == 3)
    }

    @Test func readsOnlyFilesFromAListing() throws {
        #expect(
            try saved("/a", 1, time: "1959-12-31T23:59:59.5Z").modified
                == .init(seconds: -315_619_201, nanoseconds: 500_000_000))
        for line in [
            #"{"type":"dir","path":"/a","mtime":"2026-09-21T14:13:20Z","inode":7}"#,
            #"{"type":"file","path":"/a","size":1,"mtime":"2026-09-21T14:13:20Z"}"#,
            #"{"type":"file","path":"/a","size":1,"mtime":"yesterday","inode":7}"#,
            #"{"message_type":"snapshot","id":"abc"}"#, "warning",
        ] {
            #expect(SnapshotFile(line: line) == nil, "\(line)")
        }
    }

    /// Every line of a large snapshot is looked at for a few files. Reading the times takes far longer
    /// than the rest.
    @Test func linesThatNobodyWantsAreQuick() {
        let line =
            #"{"type":"file","path":"/a","size":1,"mtime":"2026-09-21T14:13:20.123456789+02:00","inode":7}"#
        func time(isWanted: Bool) -> Duration {
            ContinuousClock().measure {
                for _ in 0..<2000 {
                    #expect((SnapshotFile(line: line) { _ in isWanted } != nil) == isWanted)
                }
            }
        }
        #expect(time(isWanted: false) * 2 < time(isWanted: true))
    }

    /// Both may download at the same moment.
    @Test func twoPlacesTogetherUseNoMoreThanOneAlone() {
        func largest(freeSpace: Int64, isShared: Bool) -> Int64 {
            // In steps of 50 MB, the largest file that is not left out.
            50
                * ((0...400).last {
                    DownloadPlan(
                        files: [file("/a", 50 * $0)], freeSpace: freeSpace, isShared: isShared
                    ).leftOut.isEmpty
                } ?? 0)
        }
        for freeSpace in [0, 3_000_000_000, 3_100_000_000, 13_000_000_000] as [Int64] {
            let (alone, shared) = (
                largest(freeSpace: freeSpace, isShared: false),
                largest(freeSpace: freeSpace, isShared: true)
            )
            #expect(2 * shared <= alone && shared >= alone / 2 - 50, "\(freeSpace)")
        }
        // Small files are not counted, so what counts as small is less too.
        let files = [file("/a", 499), file("/b", 251)]
        #expect(
            DownloadPlan(files: files, freeSpace: 13_000_000_000, isShared: true).leftOut.isEmpty)
        #expect(
            DownloadPlan(
                files: [file("/a", 4000), file("/b", 251)], freeSpace: 13_000_000_000,
                isShared: true
            ).leftOut.map(\.path) == ["/a"])
    }

    /// Not if the file would be too large for one place as well.
    @Test func theSecondPlaceIsNamedAsTheReasonOnlyIfItIs() throws {
        func reason(_ size: Int64, isShared: Bool) throws -> String {
            let plan = DownloadPlan(
                files: [file("/a", size)], freeSpace: 13_000_000_000, isShared: isShared)
            return try #require(plan.leftOut.first).reason
        }
        // 10 GB above the floor, of which 8.5 may be used, or half of that.
        #expect(try reason(8000, isShared: true).contains("two backup places"))
        #expect(try !reason(9000, isShared: true).contains("two backup places"))
        #expect(try !reason(9000, isShared: false).contains("two backup places"))
    }

    @Test func leavingOutIsNeverComplete() {
        let items = [MissedItem(path: "/a", reason: "large")]
        let other = MissedItem(path: "/b", reason: "locked")
        let complete = BackupResult.complete(snapshotID: "abc", vanished: ["/c"])
        #expect(complete.withGaps([]) == complete)
        #expect(complete.withGaps(items) == .incomplete(snapshotID: "abc", missed: items))
        #expect(
            BackupResult.incomplete(snapshotID: "abc", missed: [other]).withGaps(items)
                == .incomplete(snapshotID: "abc", missed: [other] + items))
        #expect(BackupResult.failed(reason: "x").withGaps(items) == .failed(reason: "x"))
    }
}
