import BackfetchCore
import Foundation

/// A file or folder on the volume. Only used while holding the lock of ``VolumeJobs``.
final class VolumeNode: @unchecked Sendable {
    /// The snapshot that files and folders are in. One object for all of them, because the ID can change.
    final class Source: @unchecked Sendable {
        var snapshotID: String
        init(_ snapshotID: String) { self.snapshotID = snapshotID }
    }

    /// What is in a folder.
    enum Contents {
        /// Made by us, and always complete.
        case ours
        /// The folder of a time.
        case entries([VolumeLayout.Entry])
        /// Whatever restic lists for ``VolumeNode/path``.
        case inBackup
    }

    let id: UInt64
    /// The name on the volume, at most 255 bytes.
    var name: Data
    weak var parent: VolumeNode?
    /// Kind, size, dates and attributes.
    var entry: TreeEntry
    let source: Source?
    /// The full path in the snapshot. Nil if it is no valid text, so that restic cannot be asked for it.
    let path: String?

    // For a folder.
    var contents = Contents.ours
    var isLoading = false
    var isLoaded = false
    private(set) var children: [VolumeNode] = []
    /// Counts the changes of the list.
    private(set) var version: UInt32 = 0
    private var byName: [Data: VolumeNode] = [:]
    /// Swift takes both Unicode forms of an umlaut for equal, as macOS does.
    private var byText: [String: VolumeNode] = [:]

    // For a file.
    var stored = VolumeContents.Stored.no
    /// Fetching it together with others did not work.
    var mustBeAlone = false

    /// Why and when the last try to load it has failed.
    var failure: (error: NFSError, time: SuspendingClock.Instant)?
    /// The file `._<name>` for its attributes, once somebody has asked for it.
    var attributeFile: VolumeNode?
    /// The contents of such a file.
    var data: Data?

    init(
        id: UInt64, name: Data, parent: VolumeNode?, entry: TreeEntry, source: Source? = nil,
        path: String? = nil
    ) {
        self.id = id
        self.name = name
        self.parent = parent
        self.entry = entry
        self.source = source
        self.path = path
    }

    var isFolder: Bool { entry.kind == .folder }

    /// A failure counts for a few seconds, so that all who are waiting hear of it, and is then tried again.
    var recentFailure: NFSError? {
        guard let failure, failure.time.duration(to: .now) < .seconds(5) else { return nil }
        return failure.error
    }

    /// Replaces the whole list.
    func setChildren(_ children: [VolumeNode]) {
        self.children = children
        byName = Dictionary(children.map { ($0.name, $0) }) { first, _ in first }
        byText = Dictionary(
            children.compactMap { child in
                String(validating: child.name, as: UTF8.self).map { ($0, child) }
            }
        ) { first, _ in first }
        version += 1
    }

    /// The child with this name, by its exact bytes if there is one.
    func child(_ name: Data) -> VolumeNode? {
        byName[name] ?? String(validating: name, as: UTF8.self).flatMap { byText[$0] }
    }

    /// In front of the name of the file with the attributes of another one.
    static let attributePrefix = Data("._".utf8)

    /// The child whose attributes a file with this name has. macOS takes every "._X" next to an "X" for that. So a
    /// real file with such a name would, if we showed it, make "X" impossible to copy.
    func childWithAttributes(in name: Data) -> VolumeNode? {
        guard name.starts(with: Self.attributePrefix), let child = child(name.dropFirst(2)) else {
            return nil
        }
        return child.entry.attributes.isEmpty && byName[name] == nil ? nil : child
    }
}
