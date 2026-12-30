import Testing

@testable import BackfetchCore

struct FullDiskTests {
    /// Of 1 TB, 20 GB have to stay free.
    private func space(_ free: Int64) -> FullDisk.Space {
        .init(free: free, size: 1_000_000_000_000)
    }

    private static let limit = FullDisk.limit
    private static let margin: Int64 = 20_000_000_000

    /// Without the free space, nobody can say that a backup disk is full: it can be a server.
    @Test(
        arguments: [
            "unable to save: write /x: no space left on device",
            "unable to save snapshot: open /repo/data/a0/a01b-tmp-12: no such file or directory",
        ],
        [
            (margin - 1, limit, .backupDisk), (margin - 1, limit - 1, .backupDisk),
            (margin, limit - 1, .mac), (margin, limit, .backupDisk), (margin, nil, .backupDisk),
            (nil, limit - 1, .mac), (nil, limit, nil), (nil, nil, nil),
        ] as [(Int64?, Int64?, FullDisk?)])
    func ifResticFindsNoSpaceTheFreeSpaceSaysWhere(
        reason: String, space: (backupDisk: Int64?, mac: Int64?, expected: FullDisk?)
    ) {
        let result = FullDisk(
            reason: reason, backupDisk: space.backupDisk.map(self.space),
            mac: space.mac.map(self.space))
        #expect(result == space.expected)
    }

    /// Only then a restore may do without a lock.
    @Test(
        arguments: [
            (
                "unable to create lock in backend: open /r/locks/a-tmp-1: no space left on device",
                true
            ),
            ("unable to create lock in backend: open /r/locks/a: permission denied", false),
            ("unable to create lock in backend: repository is already locked by PID 1", false),
            ("write /new/a: no space left on device", false),
        ])
    func aLockWithoutSpaceIsRecognised(reason: String, isExpected: Bool) {
        #expect(FullDisk.hasStoppedLock(reason: reason) == isExpected)
    }

    /// Above the margin, restic's own reason is shown, also on a small disk with less than 500 MB free.
    @Test(arguments: ["open /x: no such file or directory", "tree abc not found"])
    func whateverResticSaysOnlyTheMarginMakesTheBackupDiskFull(reason: String) {
        func result(_ free: Int64, _ size: Int64) -> FullDisk? {
            FullDisk(reason: reason, backupDisk: .init(free: free, size: size), mac: space(0))
        }
        #expect(result(199_999_999, 10_000_000_000) == .backupDisk)
        #expect(result(200_000_000, 10_000_000_000) == nil)
    }

    /// restic has removed its unfinished files by the time we look.
    @Test func aBackupThatWasStoppedAtTheMarginMetAFullDisk() {
        let reason = FullDisk.backupDisk.explanation
        #expect(
            FullDisk(reason: reason, backupDisk: space(20_100_000_000), mac: nil) == .backupDisk)
    }

    /// Next to it, the status can say that no old backups can be removed.
    @Test func theExplanationPromisesNoRoom() {
        #expect(FullDisk.backupDisk.explanation.contains("makes room if it can"))
    }

    @Test func aLargeDiskNeedsNoMoreThan20GB() {
        let size: Int64 = 4_000_000_000_000
        #expect(FullDisk.Space(free: Self.margin - 1, size: size).isBelowMargin)
        #expect(!FullDisk.Space(free: Self.margin, size: size).isBelowMargin)
        #expect(FullDisk.Space(free: 0, size: size).goal(afterWriting: 0) == 2 * Self.margin)
    }

    @Test func whatHasToStayFreeIsNoRoomForBackups() {
        #expect(space(Self.margin + 5).room == 5 && space(Self.margin).room == 0)
        #expect(space(0).room == 0)
    }

    @Test func theGoalDoublesAndIsAtLeastTheMarginTwice() {
        let space = FullDisk.Space(free: 0, size: 1000)
        // 20 have to stay free as well.
        #expect(space.goal(afterWriting: 0) == 40 && space.goal(afterWriting: 10) == 40)
        #expect(space.goal(afterWriting: 11) == 42 && space.goal(afterWriting: 300) == 620)
    }
}
