import Foundation
import Testing

@testable import BackfetchCore

struct BackupSettingsTests {
    private func disk(_ name: String? = "T7", limit: Int64? = nil) throws -> SavedDestination {
        SavedDestination(
            destination: .folder(try .init(volume: UUID(), path: "backup")),
            repositoryID: UUID().uuidString, diskName: name, sizeLimit: limit)
    }

    private func server(limit: Int64? = nil) throws -> SavedDestination {
        SavedDestination(
            destination: .s3(
                try .init(
                    endpoint: "https://s3.example.com", bucket: "a", prefix: nil, region: "eu")),
            repositoryID: "s3", diskName: "ignored", sizeLimit: limit)
    }

    private func settings(_ destinations: SavedDestination...) -> BackupSettings {
        var settings = BackupSettings(host: "mac", selection: Selection(scope: .everything))
        for destination in destinations { settings.add(destination) }
        return settings
    }

    @Test func survivesBeingSaved() throws {
        var original = settings(try disk(), try server(limit: 5), try disk())
        original.opensAtLogin = false
        original.isTurnedOff = true
        let data = try JSONEncoder().encode(original)
        #expect(try JSONDecoder().decode(BackupSettings.self, from: data) == original)
        let fixed = BackupSettings(
            host: "mac", sources: ["/a//b/"], exclusions: [try #require(Exclusion(rawValue: "/c"))])
        #expect(fixed.sources == ["/a/b"])
        let saved = try JSONDecoder().decode(
            BackupSettings.self, from: JSONEncoder().encode(fixed))
        #expect(saved == fixed && saved.selection == nil)
    }

    /// They must not look like settings without a destination.
    @Test func settingsOfAnOlderVersionAreNotRead() throws {
        let url = try #require(
            Bundle.module.url(
                forResource: "config-1", withExtension: "json", subdirectory: "Fixtures"))
        let data = try Data(contentsOf: url)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(BackupSettings.self, from: data)
        }
    }

    @Test func everyDestinationHasANameOfItsOwn() throws {
        let settings = settings(
            try disk(), try disk("t7"), try disk("T7 2"), try disk(nil), try disk(nil),
            try server(), try server())
        #expect(
            settings.destinations.map(\.name) == [
                "T7", "t7 2", "T7 2 2", "Backup disk", "Backup disk 2", "s3.example.com",
                "s3.example.com 2",
            ])
        #expect(settings.destination(named: "S3.EXAMPLE.COM 2")?.name == "s3.example.com 2")
        #expect(settings.destination(named: "T") == nil)
    }

    /// If one of them is missing here, decide whether it exists once or for each destination.
    @Test func aBackupHasWhatIsSharedAndWhatBelongsToItsDestination() throws {
        let settings = settings(try disk(limit: 7), try server(limit: 5))
        #expect(settings.destinations.map(\.sizeLimit) == [nil, 5])
        for destination in settings.destinations {
            let backup = settings.configuration(for: destination)
            #expect(backup.host == "mac" && backup.selection == Selection(scope: .everything))
            #expect(backup.destination == destination.destination)
            #expect(backup.repositoryID == destination.repositoryID)
            #expect(backup.sizeLimit == destination.sizeLimit)
            #expect(Mirror(reflecting: backup).children.count == 7)
        }
        let fixed = BackupSettings(
            host: "mac", sources: ["/a"], exclusions: [try #require(Exclusion(rawValue: "/a/b"))])
        let backup = fixed.configuration(for: try disk())
        #expect(backup.sources == ["/a"] && backup.exclusions.map(\.rawValue) == ["/a/b"])
    }

    @Test func aChangeOfOneDestinationLeavesTheOthersAlone() throws {
        let all = [try server(limit: 1), try server(limit: 2), try server(limit: 3)]
        for index in all.indices {
            var settings = settings(all[0], all[1], all[2])
            let before = settings
            let id = all[index].id
            settings.setSizeLimit(9, of: id)
            settings.setSizeLimit(9, of: UUID())
            #expect(settings[id: id]?.sizeLimit == 9)
            settings.remove(id)
            settings.remove(id)
            #expect(settings.destinations == before.destinations.filter { $0.id != id })
            #expect(settings[id: id] == nil)
        }
    }
}
