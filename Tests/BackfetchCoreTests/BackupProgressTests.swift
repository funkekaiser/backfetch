import Foundation
import Testing

@testable import BackfetchCore

struct BackupProgressTests {
    @Test(
        arguments: [
            .init(phase: .preparing), .init(phase: .checking), .init(phase: .makingRoom),
            .init(
                phase: .backingUp,
                counters: .init(
                    filesDone: 1, totalFiles: 2, bytesDone: 3, totalBytes: 4, currentFiles: ["/a"])),
        ] as [BackupProgress])
    func survivesBeingSaved(progress: BackupProgress) throws {
        let data = try JSONEncoder().encode(progress)
        #expect(try JSONDecoder().decode(BackupProgress.self, from: data) == progress)
    }
}
