import Foundation
import Testing

@testable import BackfetchCore

@Suite struct VolumeLayoutTests {
    private let vienna = TimeZone(identifier: "Europe/Vienna")

    private func snapshot(
        _ id: String, _ time: String, tags: [String] = ["backfetch", "complete"],
        original: String? = nil
    ) throws -> Snapshot {
        Snapshot(
            id: id, time: try Date(time, strategy: .iso8601), host: "h", paths: ["/Users/a"],
            tags: tags, original: original)
    }

    private func moments(_ snapshots: [Snapshot]) throws -> [VolumeLayout.Moment] {
        VolumeLayout.moments(for: snapshots, timeZone: try #require(vienna))
    }

    @Test func showsDayThenTimeThenWhat() throws {
        let moment = try #require(try moments([snapshot("1", "2026-12-29T12:00:59Z")]).first)
        #expect(moment.day == "2026-12-29")
        #expect(moment.time == "13.00")
        #expect(moment.date == (try Date("2026-12-29T12:00:59Z", strategy: .iso8601)))
        #expect(
            moment.entries == [
                .init(name: "Home Folder", snapshotID: "1", folder: "/Users/a"),
                .init(
                    name: "iCloud Drive", snapshotID: "1",
                    folder: "/Users/a/Library/Mobile Documents/com~apple~CloudDocs",
                    mayBeMissing: true),
            ])
    }

    @Test func saysWhatIsIncompleteAndLeavesOutWhatIsNoBackup() throws {
        let found = try moments([
            snapshot("3", "2026-12-29T14:00:00Z", tags: ["backfetch"]),
            snapshot("2", "2026-12-29T13:00:00Z", tags: ["backfetch", "incomplete"]),
            snapshot("1", "2026-12-29T12:00:00Z", tags: ["other"]),
        ])
        #expect(found.map(\.time) == ["14.00 (incomplete)", "15.00 (incomplete)"])
        // Only the time says so. What was backed up has the same name in every backup.
        #expect(found.allSatisfy { $0.entries.map(\.name) == ["Home Folder", "iCloud Drive"] })
        #expect(found.allSatisfy { $0.about != nil })
    }

    /// One would hide the other.
    @Test func givesEachItsOwnName() throws {
        let found = try moments([
            snapshot("c", "2026-10-25T01:30:00Z"), snapshot("a", "2026-10-25T00:30:00Z"),
            snapshot("b", "2026-10-25T00:30:30Z"),
        ])
        #expect(found.map(\.id) == ["a", "b", "c"])
        #expect(found.map(\.time) == ["02.30", "02.30 (2)", "02.30 (3)"])
    }

    @Test func staysTheSameWithAnotherLabel() throws {
        let old = try moments([snapshot("1", "2026-12-29T12:00:00Z")])
        let new = try moments([snapshot("2", "2026-12-29T12:00:00Z", original: "1")])
        #expect(old.map(\.id) == new.map(\.id))
        #expect(new.first?.entries.first?.snapshotID == "2")
    }

    @Test(arguments: [
        ("T7", "Backups on T7"), ("a/b:c\nd", "Backups on a-b-c-d"), ("  ", "Backups"),
        ("🐶 Disk", "Backups on 🐶 Disk"), ("me@my-server", "Backups on me@my-server"),
    ])
    func namesTheVolume(place: String, name: String) {
        #expect(VolumeLayout.volumeName(for: place) == name)
    }

    @Test(arguments: ["ü", "🐶", "x", "👨‍👩‍👧‍👦"])
    func shortensLongNames(letter: String) {
        let name = VolumeLayout.volumeName(for: String(repeating: letter, count: 500))
        #expect(name.hasPrefix("Backups on \(letter)"))
        #expect(name.hasSuffix("\(letter)…"))
        #expect(name.decomposedStringWithCanonicalMapping.utf8.count <= 255)
    }
}
