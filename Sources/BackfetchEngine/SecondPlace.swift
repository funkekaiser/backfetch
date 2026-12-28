import BackfetchCore
import Foundation
import Synchronization

/// The settings of one place, as they are saved.
///
/// The second place has no copy of the settings that both share. They are read from the first place each time, so
/// if those cannot be read, there are no backups to either.
struct SavedSettings: Sendable {
    /// Only one change of the settings or the background jobs of either place at a time. Otherwise two changes
    /// could undo each other, and two setups could choose the same place.
    static let changing = Mutex(())

    /// The folder of the place.
    let store: JSONStore
    let place: Place

    /// The same for the other place.
    var other: SavedSettings {
        let folder =
            place == .first
            ? store.folder.appending(path: Self.secondFolder)
            : store.folder.deletingLastPathComponent()
        return SavedSettings(store: JSONStore(unchecked: folder), place: place.other)
    }

    /// The same for one of the two places.
    func of(_ place: Place) -> SavedSettings { place == self.place ? self : other }

    /// Inside our own folder, which is that of the first place.
    private static let secondFolder = "second"

    /// Whether setup was finished for this place, even if the settings cannot be read or used.
    var isThere: Bool { access(store.folder.appending(path: FileName.config).path, F_OK) == 0 }

    /// What the file of this place contains. For the second place, the shared settings are missing.
    func saved() throws -> Configuration? {
        try store.read(Configuration.self, from: FileName.config)
    }

    /// The settings, if setup was finished on this Mac and in this account. Throws ``DamagedSettings``.
    func finished() throws -> Configuration? { try own().map(withSharedSettings) }

    /// The same, but for the second place without the settings that both share. That is enough to open its
    /// backups, also while those of the first place are damaged.
    func own() throws -> Configuration? {
        let settings: Configuration?
        do { settings = try saved() } catch is UnreadableFile {
            throw DamagedSettings(place: place)
        }
        guard let settings, try settings.host == ThisMac.id() else { return nil }
        return settings
    }

    /// Whether this place gets backups from this Mac. Settings that came along from another Mac do not count.
    var isInUse: Bool { (try? own()) != nil }

    /// The settings for a backup, which itself refuses those from another Mac.
    func forBackup() throws -> Configuration? {
        guard let settings = try saved() else { return nil }
        return try settings.host == ThisMac.id() ? withSharedSettings(settings) : settings
    }

    private func withSharedSettings(_ settings: Configuration) throws -> Configuration {
        if place == .first { return settings }
        // Without a first place, nobody knows what to back up. That must not look like no second place.
        guard let first = try other.finished() else { throw DamagedSettings() }
        return settings.takingSharedSettings(from: first)
    }

    /// Changes only what `change` changes, in the settings as they are now.
    func change(_ change: (inout Configuration) throws -> Void) throws {
        try Self.changing.withLock { _ in
            guard var settings = try finished() else { throw NotSetUp() }
            try change(&settings)
            try save(settings)
        }
    }

    /// Saves the settings of this place. For the second one, without those that both share.
    func save(_ settings: Configuration) throws {
        try store.write(
            place == .first ? settings : settings.withoutSharedSettings, to: FileName.config)
    }
}

extension SecretStore {
    /// The secrets of one place, if this has those of both. Under names of their own, so that entering a key again
    /// for one place never replaces that of the other.
    func entries(of place: Place) -> any SecretStore {
        place == .first ? self : SecretsOfSecondPlace(all: self)
    }
}

private struct SecretsOfSecondPlace: SecretStore {
    var all: any SecretStore

    func secret(for account: String) throws -> String? {
        try all.secret(for: SecretName.inSecondPlace(account))
    }
    func add(_ secret: String, for account: String) throws {
        try all.add(secret, for: SecretName.inSecondPlace(account))
    }
    func remove(_ account: String) throws { try all.remove(SecretName.inSecondPlace(account)) }
}

extension SecretName {
    static func inSecondPlace(_ name: String) -> String { "second-\(name)" }
}
