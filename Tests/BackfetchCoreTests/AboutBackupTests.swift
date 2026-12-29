import Foundation
import Testing

@testable import BackfetchCore

@Suite struct AboutBackupTests {
    private let time = Date(timeIntervalSince1970: 1_800_000_000)
    private let missed = [
        MissedItem(
            path: "/Users/a/Library/Mobile Documents/com~apple~CloudDocs/Film.mov",
            reason: "It does not fit on this Mac."),
        MissedItem(
            path: "/Users/a/Music/Süd", reason: "open /Users/a/Music/Süd: permission denied"),
        MissedItem(path: "/Users/a", reason: "Odd."),
    ]

    private func about(
        _ label: String?, _ lastAttempt: Status.Attempt? = nil
    ) -> AboutBackup? {
        let snapshot = Snapshot(
            id: "1", time: time, host: "h", paths: ["/Users/a"],
            tags: ["backfetch"] + [label].compactMap { $0 })
        return AboutBackup(snapshot, lastAttempt: lastAttempt)
    }

    private func attempt(after seconds: TimeInterval, _ outcome: Status.Outcome) -> Status.Attempt {
        .init(start: time + seconds, end: time + 100, outcome: outcome)
    }

    @Test func thereIsNoneIfNothingIsWrong() {
        #expect(about("complete") == nil)
        #expect(about("complete", attempt(after: 0, .incomplete(missed: missed))) == nil)
    }

    /// The date of the backup has only full seconds.
    @Test func namesWhatWasMissedAsItIsCalledOnTheVolume() throws {
        let about = try #require(
            about("incomplete", attempt(after: 0.9, .incomplete(missed: missed))))
        #expect(
            about.text(absent: []) == """
                This backup is incomplete. Something you look for may be missing here but be in another one.

                Not backed up properly:

                iCloud Drive/Film.mov
                It does not fit on this Mac.

                Home Folder/Music/Süd
                Your user account may not open this. You can change that in Finder, with Get Info under Sharing & Permissions.

                Home Folder
                Odd.

                """)
    }

    /// A list of another backup would be a guess.
    @Test func neverGuesses() throws {
        for attempt in [
            nil, attempt(after: 3600, .incomplete(missed: missed)),
            attempt(after: -1, .incomplete(missed: missed)),
            attempt(after: 0, .incomplete(missed: [])),
            attempt(after: 0, .failed(reason: "Broken.")),
        ] {
            let text = try #require(about("incomplete", attempt)).text(absent: ["iCloud Drive"])
            #expect(text.contains("Backfetch does not know what exactly is missing."))
            #expect(text.contains("It has no “iCloud Drive”."))
            #expect(!text.contains("Film") && !text.contains("Broken"))
        }
    }

    /// After a crash. It may have everything.
    @Test func withoutALabelItSaysThatItWasNotFinished() throws {
        let text = try #require(about(nil)).text(absent: [])
        #expect(
            text.hasPrefix("This backup was not finished properly, so something may be missing."))
    }
}
