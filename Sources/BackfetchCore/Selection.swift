/// What the user has chosen to back up. ``sourcesAndExclusions(home:library:)`` applies it at every start, so a
/// new folder is included by itself.
public struct Selection: Codable, Equatable, Sendable {
    /// How much of the home folder.
    public enum Scope: String, Codable, Sendable, CaseIterable {
        /// "My files": the home folder with hidden files, and of `~/Library` only the iCloud folders.
        case myFiles
        /// "Everything": the whole home folder. Needs Full Disk Access.
        case everything
    }

    /// How much of the home folder.
    public var scope: Scope
    /// Files and folders that the user has left out, as full paths.
    public private(set) var leftOut: [String] = []

    /// Creates a selection that leaves nothing out.
    public init(scope: Scope = .myFiles) { self.scope = scope }

    /// iCloud Drive, and next to it the iCloud folders of apps.
    private static let iCloudFolder = "Mobile Documents"

    /// Leaves out a file or a folder with everything in it, from the next backup on.
    ///
    /// - Parameters:
    ///   - path: the full path, spelled as on the disk. With another spelling it would still be backed up.
    ///   - home: the home folder.
    public mutating func leaveOut(_ path: String, home: String) throws {
        guard let path = ResticPattern.cleanAbsolutePath(path),
            let home = ResticPattern.cleanAbsolutePath(home)
        else { throw InvalidConfiguration("“\(path)” is not a plain full path.") }
        guard path != home else {
            throw InvalidConfiguration(
                "This is your whole home folder, so nothing would be left to back up. Choose something in it."
            )
        }
        guard path.utf8.starts(with: "\(home)/".utf8) else {
            throw InvalidConfiguration(
                "“\(path)” is not in your home folder, so it is not backed up anyway.")
        }
        guard path != "\(home)/Library" else {
            throw InvalidConfiguration(
                "The Library folder also contains iCloud Drive, which would be left out too. Choose folders "
                    + "inside it instead.")
        }
        _ = try Self.exclusion(for: path)
        if !leftOut.contains(path) { leftOut.append(path) }
    }

    /// Backs this up again, from the next backup on.
    public mutating func include(_ path: String) { leftOut.removeAll { $0 == path } }

    /// The rule for what is backed up.
    ///
    /// Other folders in `~/Library` are excluded one by one, because an exclusion of `~/Library` itself would
    /// take the iCloud folders along. One that appears after `library` was read is backed up once.
    ///
    /// - Parameters:
    ///   - home: the full path of the home folder.
    ///   - library: the names of everything that is in `~/Library` right now.
    public func sourcesAndExclusions(
        home: String, library: [String]
    ) throws -> (sources: [String], exclusions: [Exclusion]) {
        guard let home = ResticPattern.cleanAbsolutePath(home) else {
            throw InvalidConfiguration("“\(home)” is not a plain full path.")
        }
        var exclusions: [Exclusion] = []
        if scope == .myFiles {
            // A name that cannot be excluded alone is backed up.
            exclusions = library.filter { $0 != Self.iCloudFolder }
                .compactMap { try? Self.exclusion(for: "\(home)/Library/\($0)") }
        }
        // Each exclusion is compared with every file, so none is there twice.
        for exclusion in DefaultExclusion.all(home: home).map(\.exclusion)
            + (try leftOut.map(Self.exclusion))
        where !exclusions.contains(where: { $0.matches(exclusion.rawValue) }) {
            exclusions.append(exclusion)
        }
        return ([home], exclusions)
    }

    /// Leaves out exactly this path. In an exclusion, a folder that is just called `*` would stand for all.
    private static func exclusion(for path: String) throws -> Exclusion {
        guard !path.split(separator: "/").contains("*"), let exclusion = Exclusion(rawValue: path)
        else {
            throw InvalidConfiguration(
                "“\(path)” cannot be left out because of its name. Rename it, or leave out the folder around "
                    + "it.")
        }
        return exclusion
    }
}
