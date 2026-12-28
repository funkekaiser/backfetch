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
            backupDisk.map { .init(volume: 1, free: $0) }, mac.map { .init(volume: 2, free: $0) })
        #expect(result == expected)
    }

    @Test func aBackupOnTheSameDiskAsTheTemporaryFilesFillsThatDisk() {
        let space = FullDisk.Space(volume: 1, free: Self.full)
        #expect(fullDisk(space, space) == .backupDisk)
    }

    @Test func otherFailuresAreLeftAlone() {
        let space = FullDisk.Space(volume: 1, free: 0)
        #expect(FullDisk(reason: "no such host", backupDisk: space, mac: space) == nil)
    }

    @Test func onlyAFullBackupDiskIsCleanedUp() {
        #expect(FullDisk.backupDisk.includesBackupDisk && FullDisk.both.includesBackupDisk)
        #expect(!FullDisk.mac.includesBackupDisk)
    }
}
