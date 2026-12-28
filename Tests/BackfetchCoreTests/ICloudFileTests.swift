import Testing

@testable import BackfetchCore

struct ICloudFileTests {
    private let recorded = FileState(
        size: 10, modified: .init(seconds: 100, nanoseconds: 5),
        changed: .init(seconds: 200, nanoseconds: 0), isRegularFile: true,
        isICloudOnly: true, inode: 7)

    private func reason(_ change: (inout FileState) -> Void) -> EvictionSkipReason? {
        var now = recorded
        now.isICloudOnly = false
        change(&now)
        return ICloudFile(path: "/a", state: recorded).reasonToKeep(now: now)
    }

    @Test func aDownloadedAndOtherwiseUnchangedFileMayGo() {
        #expect(reason { _ in } == nil)
    }

    /// iCloud rounds the time when it downloads a file (docs/icloud-findings.md). Without this rule
    /// nothing would ever be evicted.
    @Test(arguments: [(100, 0), (100, 124), (100, 1005), (99, 999_999_500)])
    func aTimeRoundedByTheDownloadIsNotAChange(seconds: Int, nanoseconds: Int) {
        let time = FileState.Timestamp(seconds: seconds, nanoseconds: nanoseconds)
        #expect(reason { $0.modified = time } == nil)
    }

    @Test func aFileThatWasLocalStays() {
        var state = recorded
        state.isICloudOnly = false
        #expect(ICloudFile(path: "/a", state: state).reasonToKeep(now: state) == .wasLocal)
    }

    @Test func aChangedFileStays() {
        #expect(reason { $0.size = 11 } == .changed)
        #expect(reason { $0.modified.seconds = 101 } == .changed)
        #expect(reason { $0.modified.seconds = 99 } == .changed)
        #expect(reason { $0.modified.seconds = .min } == .changed)
        #expect(reason { $0.modified.nanoseconds = 1006 } == .changed)
        #expect(
            reason { $0.modified = .init(seconds: 99, nanoseconds: 999_999_004) } == .changed)
        #expect(reason { $0.isRegularFile = false } == .changed)
    }

    @Test func nothingToDoWhenThereIsNoLocalCopy() {
        #expect(reason { $0.isICloudOnly = true } == .alreadyICloudOnly)
        #expect(ICloudFile(path: "/a", state: recorded).reasonToKeep(now: nil) == .deleted)
    }
}
