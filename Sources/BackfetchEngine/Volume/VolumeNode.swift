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
        /// The folder of a time, with what is wrong with that backup.
        case entries([VolumeLayout.Entry], AboutBackup?)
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

    /// Which moment the folder of a time stands for: ``VolumeLayout/Moment/id``.
    var momentID: String?

    // For a folder.
    var contents = Contents.ours
    var isLoading = false
    var isLoaded = false
    private(set) var children: [VolumeNode] = []
    /// What the folder shows, made by ``VolumeTree/list(_:)`` when it is needed.
    var list: [VolumeNode]?
    /// Counts the changes of the list.
    private(set) var version: UInt32 = 0
    private var byName: [Data: VolumeNode] = [:]
    /// Swift takes both Unicode forms of an umlaut for equal, as macOS does.
    private var byText: [String: VolumeNode] = [:]

    // For a file.
    var stored = VolumeContents.Stored.no
    /// Fetching it together with others did not work.
    var mustBeAlone = false
    /// Somebody was told to wait and has not got anything since.
    var isAwaited = false

    /// Why and when restic has failed to load it.
    var failure: (error: NFSError, time: SuspendingClock.Instant)?
    /// The file `._<name>` for its attributes, once somebody has asked for it.
    var attributeFile: VolumeNode?
    /// The contents of such a file, and of others that we make.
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

    /// Longer than macOS waits after "try later" until it asks again, which is at most 30 seconds.
    static let longestPause: Duration = .seconds(45)

    /// A failure counts until all who are waiting have heard of it, and is then tried again. Otherwise restic would
    /// be started again and again, and nobody would ever get the error.
    var recentFailure: NFSError? {
        guard let failure, failure.time.duration(to: .now) < Self.longestPause else { return nil }
        return failure.error
    }

    /// Also in all folders below it.
    func forgetFailures() {
        failure = nil
        for child in children { child.forgetFailures() }
    }

    /// Replaces the whole list.
    func setChildren(_ children: [VolumeNode]) {
        self.children = children
        list = nil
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

    /// The child whose attributes macOS would look for in a file with this name: "X" for "._X". So a real file with
    /// such a name is never shown. It would give "X" wrong attributes, or make it impossible to copy.
    func ownerOfAttributes(in name: Data) -> VolumeNode? {
        name.starts(with: Self.attributePrefix) ? child(name.dropFirst(2)) : nil
    }
}
