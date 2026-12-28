import Testing

@testable import BackfetchCore

struct FullDiskTests {
    private static let full = FullDisk.limit - 1
    private static let enough = FullDisk.limit

    private func fullDisk(_ backupDisk: FullDisk.Space?, _ mac: FullDisk.Space?) -> FullDisk? {
        FullDisk(
            reason: "unable to save: write /x: no space left on device", backupDisk: backupDisk,
            mac: mac)
    }

    @Test(
        arguments: [
            (full, enough, .backupDisk), (enough, full, .mac), (full, full, .both),
            (enough, enough, nil), (nil, enough, nil), (nil, full, .mac), (full, nil, .backupDisk),
            (nil, nil, nil),
        ] as [(Int64?, Int64?, FullDisk?)])
    func theFreeSpaceDecides(backupDisk: Int64?, mac: Int64?, expected: FullDisk?) {
        let result = fullDisk(
            backupDisk.map { .init(volume: 1, free: $0, size: 1_000_000_000) },
            mac.map { .init(volume: 2, free: $0, size: 1_000_000_000) })
        #expect(result == expected)
    }

    @Test func aBackupOnTheSameDiskAsTheTemporaryFilesFillsThatDisk() {
        let space = FullDisk.Space(volume: 1, free: Self.full, size: 1_000_000_000)
        #expect(fullDisk(space, space) == .backupDisk)
    }

    /// For the backup disk, only the free space counts: 2% of a large one.
    @Test(
        arguments: [(19_999_999_999, .backupDisk), (20_000_000_000, nil)] as [(Int64, FullDisk?)])
    func whateverResticSaysAFullBackupDiskIsNoticed(free: Int64, expected: FullDisk?) {
        let result = FullDisk(
            reason: "unable to save snapshot: open /x-tmp-1: no such file or directory",
            backupDisk: .init(volume: 1, free: free, size: 1_000_000_000_000),
            mac: .init(volume: 2, free: 0, size: 1_000_000_000_000))
        #expect(result == expected)
    }

    /// restic has removed its unfinished files by the time we look.
    @Test func aBackupThatWasStoppedAtTheMarginMetAFullDisk() {
        let space = FullDisk.Space(volume: 1, free: 20_100_000_000, size: 1_000_000_000_000)
        let reason = FullDisk.backupDisk.explanation
        #expect(FullDisk(reason: reason, backupDisk: space, mac: nil) == .backupDisk)
    }

    @Test func theGoalDoublesAndIsAtLeastTwoPercent() {
        let space = FullDisk.Space(volume: 1, free: 0, size: 1000)
        // 20 have to stay free as well.
        #expect(space.goal(afterWriting: 0) == 40 && space.goal(afterWriting: 10) == 40)
        #expect(space.goal(afterWriting: 11) == 42 && space.goal(afterWriting: 300) == 620)
    }

    @Test func onlyAFullBackupDiskIsCleanedUp() {
        #expect(FullDisk.backupDisk.includesBackupDisk && FullDisk.both.includesBackupDisk)
        #expect(!FullDisk.mac.includesBackupDisk)
    }
}
