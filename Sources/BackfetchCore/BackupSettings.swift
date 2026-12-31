import Foundation

/// Everything the user has decided, except for the secrets. This is what the file with the settings contains.
public struct BackupSettings: Codable, Equatable, Sendable {
    /// The Mac and the user account that these settings and the repositories belong to, and the host of all
    /// snapshots. Nobody else may use them.
    public var host: String
    /// What is backed up, to all destinations. Nil if the file has fixed sources instead.
    public var selection: Selection?
    /// What is backed up, as absolute paths. Empty with a ``selection``.
    public var sources: [String]
    /// What is left out. As for ``sources``.
    public var exclusions: [Exclusion]
    /// Whether the app opens at login. Nil if the user has never changed it, which means yes.
    public var opensAtLogin: Bool?
    /// Whether the user has turned Backfetch off. Then nothing starts backups, and nothing repairs that. Nil means no.
    public var isTurnedOff: Bool?
    /// Where the backups go, the oldest first. All are equal. Empty if the user has removed all of them.
    public private(set) var destinations: [SavedDestination]

    /// Creates the settings of somebody who has no destination yet.
    public init(host: String, selection: Selection) {
        self.init(host: host, sources: [], exclusions: [])
        self.selection = selection
    }

    /// Creates settings with fixed sources and without a destination.
    public init(host: String, sources: [String], exclusions: [Exclusion]) {
        self.host = host
        self.sources = sources.map { ResticPattern.cleanAbsolutePath($0) ?? $0 }
        self.exclusions = exclusions
        destinations = []
    }

    /// The destination with this ID, or nil if it is not in the list (any more).
    public subscript(id id: UUID) -> SavedDestination? {
        destinations.first { $0.id == id }
    }

    /// The destination with this name, however its letters are written.
    public func destination(named name: String) -> SavedDestination? {
        destinations.first { $0.name.lowercased() == name.lowercased() }
    }

    /// Adds a destination. If another one has its name already, it gets a number.
    public mutating func add(_ new: SavedDestination) {
        var new = new
        new.name = freeName(new.name)
        destinations.append(new)
    }

    private func freeName(_ wanted: String) -> String {
        var name = wanted
        var number = 2
        while destination(named: name) != nil {
            name = "\(wanted) \(number)"
            number += 1
        }
        return name
    }

    /// Changes how to get to the backups in one destination. If its server has another address now, it is also called
    /// after that.
    public mutating func changeLogin(
        of id: UUID, to destination: Destination, isInSecondPlace: Bool
    ) {
        guard let index = destinations.firstIndex(where: { $0.id == id }) else { return }
        var new = destinations.remove(at: index)
        if let name = destination.serverName, name != new.destination.serverName {
            new.name = freeName(name)
        }
        new.destination = destination
        new.hasLoginInSecondPlace = isInSecondPlace ? true : nil
        destinations.insert(new, at: index)
    }

    /// Removes a destination from the list. It is fine if it is not there.
    public mutating func remove(_ id: UUID) { destinations.removeAll { $0.id == id } }

    /// Changes how many bytes the backups in one destination may take.
    public mutating func setSizeLimit(_ bytes: Int64?, of id: UUID) {
        guard let index = destinations.firstIndex(where: { $0.id == id }) else { return }
        destinations[index].sizeLimit = bytes
    }

    /// Everything that one backup has to know.
    public func configuration(for destination: SavedDestination) -> Configuration {
        var result = Configuration(
            destination: destination.destination, repositoryID: destination.repositoryID,
            host: host, sources: [], exclusions: exclusions, sizeLimit: destination.sizeLimit)
        // As they are, so that the check finds what somebody has written into the file.
        result.sources = sources
        result.selection = selection
        return result
    }
}

/// One entry in the list of places where the backups go, each with a repository of its own.
public struct SavedDestination: Codable, Equatable, Identifiable, Sendable {
    /// Made up when it was added, and never used again. Its job, its folder and its login are named after it.
    public let id: UUID
    /// What to call it. No two in the list have the same one.
    public internal(set) var name: String
    /// When it came into the list. If the first backup does not get its turn for days after that, the user hears of it.
    public let added: Date
    /// Where the backups go.
    public var destination: Destination
    /// The ID that the repository got when it was created. A cloned disk has the same volume ID as
    /// the original, and only this tells them apart.
    public var repositoryID: String
    /// How many bytes the backups may take, or nil for no limit. For servers and cloud storage, which never get
    /// full. A backup may go over it, and then the oldest ones are removed.
    public var sizeLimit: Int64?
    /// Each destination has two places in the keychain for its login. A new one goes into the other place, and counts from
    /// the moment on when this is saved. So there is always a whole one. Nil means the first place.
    public internal(set) var hasLoginInSecondPlace: Bool?

    /// Creates an entry.
    ///
    /// - Parameters:
    ///   - diskName: as Finder shows it. Nil for a server, and if the disk has none.
    ///   - sizeLimit: ignored for a disk, which is its own limit.
    public init(
        id: UUID = UUID(), added: Date = .now, destination: Destination, repositoryID: String,
        diskName: String? = nil, sizeLimit: Int64? = nil
    ) {
        self.id = id
        self.added = added
        self.destination = destination
        self.repositoryID = repositoryID
        self.sizeLimit = destination.isDisk ? nil : sizeLimit
        name = destination.serverName ?? diskName ?? "Backup disk"
    }
}

extension Destination {
    /// What a server or storage is called at first. Nil for a disk.
    fileprivate var serverName: String? {
        switch self {
        case .folder: nil
        case .sftp(let server): server.host
        case .s3(let storage): String(storage.endpoint.trimmingPrefix(/https?:\/\//))
        }
    }
}
