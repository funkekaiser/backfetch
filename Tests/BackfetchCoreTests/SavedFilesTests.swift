import Foundation
import Testing

@testable import BackfetchCore

/// Frozen samples of the files that Backfetch saves. **Never change a sample of a released version:** every later one has
/// to understand it. For something new, add another sample.
struct SavedFilesTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func read<Value: Codable>(_ name: String, as type: Value.Type) throws -> Value {
        let url = try #require(
            Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures"))
        let data = try Data(contentsOf: url)
        let value = try JSONDecoder().decode(type, from: data)
        // A part under a name that is not known any more would be lost without an error.
        func parts(_ data: Data) throws -> NSObject? {
            try JSONSerialization.jsonObject(with: data) as? NSObject
        }
        let before = try #require(try parts(data))
        #expect(try parts(JSONEncoder().encode(value)) == before)
        return value
    }

    private func id(_ first: Int) -> UUID? {
        UUID(uuidString: "0000000\(first)-2222-3333-4444-555555555555")
    }

    @Test func readsTheSettings() throws {
        let settings = try read("config-2", as: BackupSettings.self)
        #expect(settings.host == "mac" && settings.sources.isEmpty && settings.exclusions.isEmpty)
        #expect(settings.isTurnedOff == true && settings.opensAtLogin == false)
        #expect(settings.selection?.scope == .everything)
        #expect(settings.selection?.leftOut == ["/Users/example/Movies"])

        let all = settings.destinations
        #expect(all.map(\.id) == [id(1), id(2), id(3)])
        #expect(all.map(\.added) == [start, start + 60, start + 120])
        #expect(all.map(\.name) == ["T7", "server.example.com", "s3.example.com"])
        #expect(all.map(\.repositoryID) == ["abc", "def", "ghi"])
        #expect(all.map(\.sizeLimit) == [nil, 500_000_000_000, 1_000_000_000_000])
        let key = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcHBwcH"
        #expect(
            try all.map(\.destination) == [
                .folder(.init(volume: #require(id(9)), path: "Backups/Mac")),
                .sftp(
                    .init(
                        user: "backup", host: "server.example.com", port: 2222,
                        path: "/backups/mac", hostKey: #require(SSHHostKey(rawValue: key)))),
                .s3(
                    .init(
                        endpoint: "https://s3.example.com", bucket: "backups", prefix: "mac",
                        region: "eu-central-1")),
            ])
    }

    /// A list, because one status cannot have everything. Each is an hour or more after the one before it.
    @Test func readsTheStatus() throws {
        let all = try read("status-2", as: [Status].self)
        #expect(
            all.map(\.lastAttempt?.outcome) == [
                .complete(vanished: ["/Users/example/gone"]),
                .incomplete(missed: [.init(path: "/Users/example/a", reason: "no")]),
                .waitingForWiFi, .waitingForDisk, .stopped,
            ])
        let starts = [0.0, 1, 2, 4, 5].map { start + $0 * 3600 }
        #expect(all.map(\.lastAttempt?.start) == starts && all.map(\.lastTurn) == starts)
        #expect(all.map(\.lastAttempt?.asked) == starts.map { $0 - 60 })
        #expect(all.map(\.lastAttempt?.end) == starts.map { $0 + 90 })
        #expect(all.allSatisfy { $0.lastComplete == start })
        #expect(all.map(\.lastSnapshot) == [start] + Array(repeating: start + 3600, count: 4))
        #expect(all.map(\.failures) == [nil, nil, nil, 1, 1])
        #expect(
            all.map(\.damage) == [nil, nil, nil]
                + Array(repeating: "pack x does not exist", count: 2))
        #expect(all[0].nextTidyUp == start + 7 * 24 * 3600)
        #expect(all[4].tidyUpProblem == "too full")

        // What went wrong before the attempts that only wait is still known.
        let now = start + 6 * 3600
        #expect(all[2].summary(now: now).contains("“/Users/example/a”"))
        #expect(all[3].summary(now: now).contains("words"))
        // A higher limit solves the last one.
        #expect(!all[4].isTidyUpDue(now: now, sizeLimit: 500_000_000_000))
    }
}
