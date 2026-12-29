import Foundation
import Testing

@testable import BackfetchCore

struct RestoreSpaceTests {
    @Test(
        arguments: [
            // Another disk: down to the last byte, whatever other programs do.
            (100, 100, 0, false, nil), (101, 100, 100, false, 1), (0, 0, 0, false, nil),
            // This Mac: 2 GB stay free.
            (100, 2_000_000_100, 2_000_000_000, true, nil),
            (101, 2_000_000_100, 2_000_000_100, true, 1),
            (0, 2_000_000_100, 1_999_999_990, true, 10), (0, 5, 5, true, 1_999_999_995),
        ] as [(Int64, Int64, Int64, Bool, Int64?)])
    func saysHowMuchIsMissing(
        total: Int64, before: Int64, now: Int64, isOnThisMac: Bool, missing: Int64?
    ) {
        let space = RestoreSpace(free: before, isOnThisMac: isOnThisMac)
        #expect(
            space.missing(for: total, now: .init(free: now, isOnThisMac: isOnThisMac)) == missing)
    }

    @Test func theMessageNamesTheFolderAndWhatToDo() {
        let folder = RestoreResult.unfinished(URL(filePath: "/new/Restored"))
        let some = RestoreError.notEnoughSpace(
            missing: 12_000_000_000, isOnThisMac: true, folder: folder
        ).description
        #expect(some.contains("at least 12 GB more, because 2 GB have to stay free on this Mac."))
        #expect(some.contains("“/new/Restored (not finished)”"))
        #expect(!some.contains("Nothing was restored"))
        let none = RestoreError.notEnoughSpace(missing: 5_000_000, isOnThisMac: false, folder: nil)
            .description
        #expect(none.contains("at least 5 MB more. Nothing was restored."))
        for text in [some, none] {
            #expect(text.contains("Your backups were not changed. Free up some space"))
        }
    }
}
