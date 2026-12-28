import Foundation
import Testing

@testable import BackfetchCore

struct SnapshotTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    // MARK: - Reading

    @Test func readsRealOutput() throws {
        let url = try #require(
            Bundle.module.url(
                forResource: "snapshots", withExtension: "json", subdirectory: "Fixtures"))
        let snapshots = try Snapshot.list(fromJSON: String(contentsOf: url, encoding: .utf8))
        #expect(snapshots.map(\.isComplete) == [false, true])
        let first = try #require(snapshots.first)
        #expect(first.id == "e87c83628ca6dddafbf7a1a0498fa9919e5cc16ec1bb793ebeba43e9b59d2244")
        #expect(first.host == "mac")
        #expect(first.paths == ["/Users/example/Documents", "/Users/example/ü"])
        #expect(first.tags == ["backfetch"])
        #expect(abs(first.time.timeIntervalSince1970 - 1_798_411_783.562834) < 0.001)
        #expect(try #require(first.end) > first.time)
    }

    private func json(time: String) -> String {
        #"{"id":"a","paths":["/a"],"time":"\#(time)"}"#
    }

    @Test(
        arguments: [
            ("2027-01-15T08:00:00Z", 0),
            ("2027-01-15T08:00:00.5Z", 0.5),
            ("2027-01-15T08:00:00.123456789Z", 0.123_456_789),
            ("2027-01-15T09:00:00+01:00", 0),
            ("2027-01-15T02:30:00.25-05:30", 0.25),
        ] as [(String, Double)])
    func readsEveryKindOfDate(text: String, offset: Double) throws {
        let snapshot = try #require(try Snapshot.list(fromJSON: "[\(json(time: text))]").first)
        #expect(abs(snapshot.time.timeIntervalSince(now) - offset) < 0.001)
    }

    @Test func anEmptyRepositoryHasNoSnapshots() throws {
        #expect(try Snapshot.list(fromJSON: "[]").isEmpty)
    }

    /// One unreadable entry must not vanish while the others look fine.
    @Test(arguments: [
        #"{"id":"b","paths":["/a"],"time":"yesterday"}"#,
        #"{"id":"b","paths":["/a"],"time":"2027-13-15T08:00:00Z"}"#,
        #"{"id":"b","paths":["/a"]}"#,
        #"{"paths":["/a"],"time":"2027-01-15T08:00:00Z"}"#,
        #"{"id":"b","time":"2027-01-15T08:00:00Z"}"#,
        "null",
    ])
    func neverDropsASnapshotSilently(bad: String) {
        #expect(throws: DecodingError.self) {
            try Snapshot.list(fromJSON: "[\(json(time: "2027-01-15T08:00:00Z")),\(bad)]")
        }
    }

    // MARK: - Choosing the parent

    private func snapshot(
        _ id: String, hoursAgo: Double, tags: [String] = ["backfetch"], host: String = "mac"
    ) -> Snapshot {
        Snapshot(
            id: id, time: now.addingTimeInterval(-hoursAgo * 3600), host: host, paths: ["/a"],
            tags: tags)
    }

    private func parent(_ snapshots: Snapshot...) -> String? {
        Snapshot.parent(from: snapshots, host: "mac", now: now)?.id
    }

    private let complete = ["backfetch", "finished", "complete"]

    /// Otherwise one file that can never be read makes every backup download the same files again.
    @Test(arguments: [[], ["finished", "missed-1"]])
    func takesTheNewestWhateverCameOfIt(tags: [String]) {
        let newest = snapshot("newest", hoursAgo: 1, tags: ["backfetch"] + tags)
        #expect(!newest.isComplete)
        #expect(parent(newest, snapshot("good", hoursAgo: 5, tags: complete)) == "newest")
    }

    @Test func ignoresSnapshotsOfOthers() {
        #expect(parent() == nil)
        #expect(
            parent(
                snapshot("by hand", hoursAgo: 1, tags: ["complete"]),
                snapshot("other Mac", hoursAgo: 1, tags: complete, host: "other")) == nil)
    }

    @Test func aSnapshotFromTheFutureIsOnlyTheLastResort() {
        #expect(
            parent(
                snapshot("future", hoursAgo: -9000, tags: complete),
                snapshot("good", hoursAgo: 5, tags: complete)) == "good")
        #expect(parent(snapshot("future", hoursAgo: -9000, tags: complete)) == "future")
    }

    // MARK: - Reduced parents

    private func reduced(_ id: String, from original: String?) -> Snapshot {
        Snapshot(
            id: id, time: ResticArguments.reducedParentTime, host: "mac", paths: ["/a"],
            tags: complete + ["rewrite"], original: original)
    }

    /// It leaves files out on purpose, but has the tags of the backup that it was made from.
    @Test func aReducedParentIsNotABackup() {
        #expect(parent(reduced("copy", from: "x")) == nil)
        #expect(!reduced("copy", from: "x").isComplete)
    }

    @Test func onlyACopyWhoseOriginalIsThereIsALeftover() {
        let snapshots = [
            snapshot("original", hoursAgo: 9, tags: complete), reduced("copy", from: "original"),
            reduced("only copy", from: "gone"), reduced("unknown", from: nil),
            snapshot("rewritten by hand", hoursAgo: 9, tags: complete + ["rewrite"]),
        ]
        #expect(Snapshot.leftovers(in: snapshots).map(\.id) == ["copy"])
    }
}
