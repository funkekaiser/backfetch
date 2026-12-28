import Testing

@testable import BackfetchCore

struct RetentionTests {
    /// Grouping by tags keeps a backup from being replaced by one that missed something else. One without
    /// "finished" must not be touched.
    @Test func touchesOnlyFinishedBackupsAndKeepsTheLabelsApart() {
        #expect(
            Retention.forgetArguments.joined(separator: " ") == """
                forget --tag backfetch,finished --group-by host,tags \
                --keep-hourly 168 --keep-daily 30 --keep-monthly unlimited
                """)
    }

    private func label(_ missed: MissedItem..., namesEveryGap: Bool = true) -> [String]? {
        Retention.label(
            for: .incomplete(snapshotID: "x", missed: missed), namesEveryGap: namesEveryGap)
    }

    @Test func theLabelSaysExactlyWhatWasMissed() throws {
        let (a, b) = (MissedItem(path: "/a", reason: "1"), MissedItem(path: "/b", reason: "2"))
        let both = try #require(label(a, b))
        #expect(both.count == 2 && both.first == "finished")
        #expect(both.last?.wholeMatch(of: /missed-[0-9a-f]{16}/) != nil)
        // Neither the order nor the reason matters.
        #expect(label(b, a, a) == both)
        #expect(label(a, MissedItem(path: "/b", reason: "3")) == both)
        #expect(label(a) != both && label(a) != label(b))
        #expect(label(MissedItem(path: "/a\nmissing /b", reason: "")) != both)
        // A copy that may be unusable is better than none, so the one must not replace the other.
        #expect(label(MissedItem(path: "/a", reason: "1", hasDoubtfulCopy: true)) != label(a))
    }

    @Test func onlyABackupWhoseGapsAreAllNamedCanBeRemovedOneDay() {
        #expect(label() == nil)
        #expect(label(MissedItem(path: "/a", reason: ""), namesEveryGap: false) == nil)
        for namesEveryGap in [true, false] {
            #expect(
                Retention.label(
                    for: .complete(snapshotID: "x", vanished: ["/a"]), namesEveryGap: namesEveryGap)
                    == ["finished", "complete"])
            #expect(
                Retention.label(for: .failed(reason: "x"), namesEveryGap: namesEveryGap) == nil)
        }
    }
}
