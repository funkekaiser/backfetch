/// Everything the user has decided in setup for one ``Place``, except for the secrets.
public struct Configuration: Codable, Equatable, Sendable {
    /// Where the backups go.
    public var destination: Destination
    /// The ID that the repository got when it was created. A cloned disk has the same volume ID as
    /// the original, and only this tells them apart.
    public var repositoryID: String
    /// The Mac and the user account that these settings and the repository belong to, and the host of all its
    /// snapshots. Nobody else may use them.
    public var host: String
    /// What the user has chosen, or nil if the file has fixed sources instead, as in the first version.
    public var selection: Selection?
    /// What is backed up, as absolute paths. With a ``selection``, it is empty until
    /// ``applyingSelection(home:library:)``.
    public var sources: [String]
    /// What is left out. As for ``sources``.
    public var exclusions: [Exclusion]
    /// Whether the app opens at login. Nil if the user has never changed it, which means yes.
    public var opensAtLogin: Bool?
    /// Whether the user has turned Backfetch off. Then nothing starts backups, and nothing repairs that. Nil means no.
    public var isTurnedOff: Bool?
    /// How many bytes the backups may take, or nil for no limit. For servers and cloud storage, which never get
    /// full. A backup may go over it, and then the oldest ones are removed.
    public var sizeLimit: Int64?
    /// The name of the backup disk at the time of setup. Nil for a server, and in files from before there was a name.
    public var placeName: String?

    /// Creates the configuration that setup saves.
    public init(
        destination: Destination, repositoryID: String, host: String, selection: Selection
    ) {
        self.init(
            destination: destination, repositoryID: repositoryID, host: host, sources: [],
            exclusions: [])
        self.selection = selection
    }

    /// Creates a configuration with fixed sources. Call ``validate()`` before using it.
    public init(
        destination: Destination, repositoryID: String, host: String, sources: [String],
        exclusions: [Exclusion], sizeLimit: Int64? = nil
    ) {
        self.destination = destination
        self.repositoryID = repositoryID
        self.host = host
        self.sources = sources.map { ResticPattern.cleanAbsolutePath($0) ?? $0 }
        self.exclusions = exclusions
        self.sizeLimit = sizeLimit
    }

    /// The ``sizeLimit`` that setup suggests: twice the size of the files, with those only in iCloud.
    public static func suggestedSizeLimit(filesSize: Int64) -> Int64 { 2 * filesSize }

    /// How many bytes to free if the backups take this many. If they are over the limit, it is 2% more than
    /// needed, so that this does not happen every hour.
    public func excess(of size: Int64) -> Int64 {
        guard let sizeLimit, size > sizeLimit else { return 0 }
        return size - sizeLimit + sizeLimit / 50
    }

    /// What to call the place where these backups go.
    public var shownPlace: String {
        switch destination {
        case .folder: placeName ?? "Backup disk"
        case .sftp(let server): server.host
        case .s3(let storage): String(storage.endpoint.trimmingPrefix(/https?:\/\//))
        }
    }

    /// The configuration of the second place, with everything that exists only once: what is backed up, opening at
    /// login, and being turned off. With a copy of its own, it could quietly lack a folder.
    ///
    /// Needed at every start. One that was forgotten has no sources, so ``validate()`` refuses it.
    public func takingSharedSettings(from first: Configuration) -> Configuration {
        var result = first
        result.destination = destination
        result.repositoryID = repositoryID
        result.host = host
        result.sizeLimit = sizeLimit
        result.placeName = placeName
        return result
    }

    /// What is saved for the second place: the opposite of ``takingSharedSettings(from:)``.
    public var withoutSharedSettings: Configuration {
        var result = Configuration(
            destination: destination, repositoryID: repositoryID, host: host, sources: [],
            exclusions: [], sizeLimit: sizeLimit)
        result.placeName = placeName
        return result
    }

    /// The configuration for one backup, with the sources and exclusions that follow from the ``selection``.
    /// Needed at every start. One that was forgotten has no sources, so ``validate()`` refuses it.
    ///
    /// For the parameters see ``Selection/sourcesAndExclusions(home:library:)``.
    public func applyingSelection(home: String, library: [String]) throws -> Configuration {
        guard let selection else { return self }
        var result = self
        (result.sources, result.exclusions) = try selection.sourcesAndExclusions(
            home: home, library: library)
        return result
    }

    /// Throws if this would leave out more than the user can expect.
    public func validate() throws {
        guard !sources.isEmpty else {
            throw InvalidConfiguration("There is nothing to back up. Choose at least one folder.")
        }
        for source in sources {
            // restic reports the clean form, so with another one no source would seem to be saved.
            guard ResticPattern.cleanAbsolutePath(source) == source else {
                throw InvalidConfiguration("“\(source)” is not a plain full path.")
            }
            // restic would save the folder, leave out everything in it, and report success.
            if let exclusion = exclusions.first(where: { $0.matches(source) }) {
                throw InvalidConfiguration(
                    "“\(source)” would be empty in the backup, because “\(exclusion.rawValue)” is "
                        + "left out.")
            }
        }
        for (index, source) in sources.enumerated() {
            let others = sources.enumerated().filter { $0.offset != index }.map(\.element)
            if let outer = others.first(where: { Self.contains($0, source) }) {
                throw InvalidConfiguration("“\(source)” is already part of “\(outer)”.")
            }
        }
    }

    private static func contains(_ folder: String, _ path: String) -> Bool {
        path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }
}

/// Why a configuration cannot be used.
public struct InvalidConfiguration: Error, Equatable, CustomStringConvertible {
    /// For the user.
    public let description: String

    init(_ description: String) { self.description = description }
}
