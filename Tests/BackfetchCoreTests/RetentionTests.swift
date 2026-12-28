import Foundation
import Testing

@testable import BackfetchCore

struct RetentionTests {
    /// Grouping by tags keeps an incomplete backup from replacing a complete one. One without a label must not
    /// be touched.
    @Test func touchesOnlyLabelledBackupsAndKeepsTheLabelsApart() {
        #expect(
            Retention.forgetArguments.joined(separator: " ") == """
                forget --tag backfetch,complete --tag backfetch,incomplete --group-by host,tags \
                --keep-hourly 24 --keep-daily 30 --keep-weekly unlimited
                """)
    }

    private func snapshot(day: Int, _ tags: [String], hour: Double = 0) -> Snapshot {
        let time = Date(timeIntervalSince1970: 1_800_057_600 + (Double(day) * 24 + hour) * 3600)
        return Snapshot(
            id: "\(day) \(hour) \(tags)", time: time, host: "mac", paths: ["/a"], tags: tags)
    }

    private let complete = ["backfetch", "complete"]
    private let incomplete = ["backfetch", "incomplete"]

    @Test func whenSpaceRunsOutOnlyOldBackupsWithALabelMayGoTheOldestFirst() {
        let recent = (0..<30).flatMap { day in
            [0, 23.9].map { snapshot(day: -2 * day, complete, hour: $0) }
        }
        let old = [
            snapshot(day: -300, incomplete), snapshot(day: -200, complete),
            snapshot(day: -59, complete, hour: 23.9),
        ]
        let others = [
            snapshot(day: -400, ["backfetch"]), snapshot(day: -400, ["complete"]),
            snapshot(day: -400, complete + ["rewrite"]).atReducedParentTime,
        ]
        #expect(Retention.removable((recent + old + others).shuffled()) == old)
    }

    @Test func theNewestCompleteBackupNeverGoes() {
        let recent = (0..<30).map { snapshot(day: -$0, incomplete) }
        let old = [-300, -200, -100].map { snapshot(day: $0, complete) }
        #expect(Retention.removable(recent + old) == Array(old.prefix(2)))
    }

    @Test func beforeTheFirstCompleteBackupNoneMayGo() {
        #expect(Retention.removable((0..<50).map { snapshot(day: -$0, incomplete) }).isEmpty)
        #expect(Retention.removable([]).isEmpty)
    }
}

extension Snapshot {
    fileprivate var atReducedParentTime: Snapshot {
        var copy = self
        copy.time = ResticArguments.reducedParentTime
        return copy
    }
}
