import BackfetchCore
import Foundation

/// All files and folders of the volume that somebody has looked at so far.
///
/// Only used while holding the lock of ``VolumeJobs``.
final class VolumeTree: @unchecked Sendable {
    enum State {
        case ready
        case notYet
        case failed(NFSError)
    }

    /// The longest name that NFS allows, in bytes. A Mac disk allows three times as much.
    private static let longestName = 255

    private let repository: VolumeRepository
    private let jobs: VolumeJobs
    /// See ``BackupVolume``.
    private let lastAttempt: @Sendable () -> Status.Attempt?
    /// Called each time after the list of backups was read, with whether some are unreadable.
    private let onList: @Sendable (Bool) -> Void
    /// All that are shown.
    private var snapshots: [Snapshot]
    /// How old the list of backups may become. It is read again when somebody looks at the volume.
    private let listLimit: Duration
    /// In seconds. A server can be slow, but a program that waits for a folder should not wait for ever.
    private let folderLimit: TimeInterval
    /// Each one at the position of its ID. They stay until the volume goes, because macOS remembers the IDs.
    private var nodes: [VolumeNode] = []
    private var isReadingList = false
    private var lastList = SuspendingClock.now
    private var isListOutdated = false

    let root: VolumeNode

    init(
        snapshots: [Snapshot], repository: VolumeRepository, jobs: VolumeJobs,
        listLimit: Duration, folderLimit: TimeInterval = 60,
        lastAttempt: @escaping @Sendable () -> Status.Attempt? = { nil },
        onList: @escaping @Sendable (Bool) -> Void = { _ in }
    ) {
        self.snapshots = snapshots
        self.repository = repository
        self.jobs = jobs
        self.listLimit = listLimit
        self.folderLimit = folderLimit
        self.lastAttempt = lastAttempt
        self.onList = onList
        root = VolumeNode(id: 0, name: Data(), parent: nil, entry: .ours(.folder, modified: .now))
        nodes = [root]
        showBackups(lastAttempt())
    }

    func node(_ id: UInt64) -> VolumeNode? {
        id < UInt64(nodes.count) ? nodes[Int(id)] : nil
    }

    /// Starts to load the list of a folder, unless it is there.
    func load(_ node: VolumeNode) -> State {
        if node.isLoaded { return .ready }
        if node.isLoading { return .notYet }
        if let error = node.recentFailure { return .failed(error) }
        switch node.contents {
        case .ours:
            return .ready
        case .entries(let entries, _):
            load(
                node,
                read: { [folderLimit] repository in
                    try entries.filter { try repository.has($0, timeLimit: folderLimit) }
                },
                show: { self.show($0, in: node) })
        case .inBackup:
            guard let source = node.source, let path = node.path else {
                return .failed(.unreadable)
            }
            let id = source.snapshotID
            load(
                node,
                read: { [folderLimit] in
                    try $0.tree(in: id, folder: path, timeLimit: folderLimit)
                },
                show: { self.show($0, in: node, source: source, path: path == "/" ? "" : path) })
        }
        return .notYet
    }

    private func load<Found: Sendable>(
        _ node: VolumeNode, read: @escaping @Sendable (Repository) throws -> Found,
        show: @escaping @Sendable (Found) -> Void
    ) {
        node.isLoading = true
        jobs.add(isForContents: false) { [repository] in
            let found = Result { try repository.use(read) }
            return {
                node.isLoading = false
                switch found {
                case .success(let found):
                    show(found)
                    node.isLoaded = true
                case .failure:
                    node.failure = (.unreadable, .now)
                    // Its label may have changed since, or it was removed.
                    self.isListOutdated = true
                }
            }
        }
    }

    // MARK: - Files and folders

    private func add(
        _ name: Data, to parent: VolumeNode, _ entry: TreeEntry, source: VolumeNode.Source? = nil,
        path: String? = nil
    ) -> VolumeNode {
        let node = VolumeNode(
            id: UInt64(nodes.count), name: name, parent: parent, entry: entry, source: source,
            path: path)
        nodes.append(node)
        return node
    }

    private func show(_ entries: [VolumeLayout.Entry], in time: VolumeNode) {
        showWithAbout(
            entries.map { entry in
                let folder = add(
                    Data(entry.name.utf8), to: time,
                    .ours(.folder, modified: time.entry.modified),
                    source: .init(entry.snapshotID), path: entry.folder)
                folder.contents = .inBackup
                return folder
            }, in: time)
    }

    /// Puts the file that says what is wrong with the backup next to these folders, if there is something to say.
    private func showWithAbout(_ folders: [VolumeNode], in time: VolumeNode) {
        guard case .entries(let entries, let about?) = time.contents else {
            return time.setChildren(folders)
        }
        let absent = entries.map(\.name).filter { name in
            !folders.contains { $0.name == Data(name.utf8) }
        }
        // With the mark at the beginning, every program knows how to read the letters.
        let data = Data("\u{FEFF}\(about.text(absent: absent))".utf8)
        let file = add(
            Data(AboutBackup.fileName.utf8), to: time,
            .ours(.file, size: Int64(data.count), modified: time.entry.modified))
        file.data = data
        time.setChildren(folders + [file])
    }

    private func show(
        _ entries: [TreeEntry], in folder: VolumeNode, source: VolumeNode.Source, path: String
    ) {
        var names = Set(entries.map(\.name))
        folder.setChildren(
            entries.map { entry in
                let text = String(validating: entry.name, as: UTF8.self)
                let node = add(
                    Self.shortened(entry.name, notIn: &names), to: folder, entry, source: source,
                    path: text.map { "\(path)/\($0)" })
                node.contents = .inBackup
                return node
            })
    }

    /// One name that is too long would make the whole folder unreadable.
    private static func shortened(_ name: Data, notIn names: inout Set<Data>) -> Data {
        guard name.count > longestName else { return name }
        let text = String(decoding: name, as: UTF8.self)
        let ending = text.split(separator: ".").last.map { ".\($0)" } ?? ""
        var number = 1
        while true {
            let end = "…" + (number > 1 ? "\(number)" : "") + (ending.utf8.count < 20 ? ending : "")
            var start = text[...]
            while start.utf8.count + end.utf8.count > 240 { start.removeLast() }
            let short = Data((start + end).utf8)
            if names.insert(short).inserted { return short }
            number += 1
        }
    }

    /// The file for the attributes of another one, if that has any.
    func attributeFile(of node: VolumeNode) -> VolumeNode? {
        if let file = node.attributeFile { return file }
        guard let parent = node.parent, !node.entry.attributes.isEmpty,
            node.name.count <= Self.longestName - 2
        else { return nil }
        let data = AttributeFile.contents(of: node.entry.attributes)
        let file = add(
            VolumeNode.attributePrefix + node.name, to: parent,
            .ours(.file, size: Int64(data.count), modified: node.entry.modified))
        file.data = data
        node.attributeFile = file
        return file
    }

    /// What a folder shows. The files for attributes have to be in it: once macOS has the whole list, it never asks
    /// for others. The list is kept, because macOS asks for a long one in hundreds of parts.
    func list(_ folder: VolumeNode) -> [VolumeNode] {
        if let list = folder.list { return list }
        let shown = folder.children.filter { folder.ownerOfAttributes(in: $0.name) == nil }
        let list = shown + shown.compactMap(attributeFile)
        folder.list = list
        return list
    }

    // MARK: - Backups

    /// Reads the list of backups again if it is old. Until that is done, the old one is shown.
    ///
    /// - Parameter isShown: whether somebody looks at the list right now.
    func updateListIfNeeded(isShown: Bool) {
        let age = lastList.duration(to: .now)
        guard (isShown && age > listLimit) || (isListOutdated && age > .seconds(10)), !isReadingList
        else { return }
        isReadingList = true
        jobs.add(isForContents: false) { [repository, lastAttempt] in
            let found = try? repository.use { repository in
                let (snapshots, areSomeUnreadable) = try repository.readableSnapshots()
                return (snapshots, all: areSomeUnreadable ? try repository.snapshotIDs() : nil)
            }
            // After the list, because a backup saves its result before its label.
            let lastAttempt = lastAttempt()
            return {
                self.isReadingList = false
                self.lastList = .now
                guard let (snapshots, all) = found else { return }
                self.isListOutdated = false
                let readable = Set(snapshots.map(\.id))
                // One that has become unreadable stays, and says so when somebody opens it. It must not disappear
                // without a word, like one that was removed.
                let unreadable = self.snapshots.filter {
                    all?.contains($0.id) == true && !readable.contains($0.id)
                }
                self.snapshots = snapshots + unreadable
                self.showBackups(lastAttempt)
                self.onList(all != nil)
            }
        }
    }

    private func showBackups(_ lastAttempt: Status.Attempt?) {
        show(
            VolumeLayout.moments(for: snapshots, lastAttempt: lastAttempt, timeZone: .current))
    }

    private func show(_ moments: [VolumeLayout.Moment]) {
        let oldDays = Dictionary(root.children.map { ($0.name, $0) }) { first, _ in first }
        var days: [VolumeNode] = []
        for (day, moments) in Dictionary(grouping: moments, by: \.day).sorted(by: {
            $0.key < $1.key
        }) {
            // The date of a folder is that of its newest backup, so that Finder can sort by it.
            let modified = moments.map(\.date).max() ?? .now
            let name = Data(day.utf8)
            let folder = oldDays[name] ?? add(name, to: root, .ours(.folder, modified: modified))
            folder.entry.modified = modified
            show(moments, in: folder)
            days.append(folder)
        }
        if !days.elementsEqual(root.children, by: ===) || root.version == 0 {
            root.setChildren(days)
        }
    }

    private func show(_ moments: [VolumeLayout.Moment], in day: VolumeNode) {
        let old = Dictionary(
            day.children.map { ($0.path ?? "", $0) }, uniquingKeysWith: { first, _ in first })
        let times = moments.map { moment in
            // It has no path in a snapshot, so that is the place for the ID of the moment.
            let folder =
                old[moment.id]
                ?? add(Data(), to: day, .ours(.folder, modified: moment.date), path: moment.id)
            var hasNewAbout = false
            if case .entries(let old, let about) = folder.contents {
                if old.map(\.name) != moment.entries.map(\.name) { folder.isLoaded = false }
                hasNewAbout = about != moment.about
                // It has a label by now, and nothing has failed with the new ID yet.
                if old.map(\.snapshotID) != moment.entries.map(\.snapshotID) {
                    folder.forgetFailures()
                }
            }
            folder.contents = .entries(moment.entries, moment.about)
            // The folders stay the same ones, because somebody may be looking into them.
            if folder.isLoaded, hasNewAbout {
                showWithAbout(folder.children.filter(\.isFolder), in: folder)
            }
            for entry in moment.entries {
                folder.child(Data(entry.name.utf8))?.source?.snapshotID = entry.snapshotID
            }
            return (folder, Data(moment.time.utf8))
        }
        let isSame =
            times.map(\.0).elementsEqual(day.children, by: ===)
            && times.allSatisfy { $0.0.name == $0.1 }
        for (folder, name) in times { folder.name = name }
        if !isSame { day.setChildren(times.map(\.0)) }
    }
}

extension Repository {
    /// What is directly in a folder of a snapshot, with everything that restic knows about it.
    func tree(
        in snapshotID: String, folder: String, timeLimit: TimeInterval
    ) throws -> [TreeEntry] {
        let (exit, lines) = try output(
            ["cat", "--no-lock", "tree", "\(snapshotID):\(folder)"], timeLimit: timeLimit)
        try Self.throwIfFailed(exit, lines)
        // Warnings can come before or after the one line with the list.
        guard let json = lines.first(where: { $0.hasPrefix("{\"nodes\"") }) else {
            throw RepositoryError.unexpectedOutput(lines.last ?? "")
        }
        return try TreeEntry.list(fromJSON: json)
    }

    fileprivate func has(_ entry: VolumeLayout.Entry, timeLimit: TimeInterval) throws -> Bool {
        guard entry.mayBeMissing else { return true }
        do {
            _ = try files(in: entry.snapshotID, folder: entry.folder, timeLimit: timeLimit)
            return true
        } catch RestoreError.notInSnapshot {
            return false
        }
    }
}
