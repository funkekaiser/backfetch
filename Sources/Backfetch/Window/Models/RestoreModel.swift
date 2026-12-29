import BackfetchCore
import Foundation
import Observation

/// The restore window: choose a backup, look around in it, and get things back into a new folder.
@MainActor @Observable
final class RestoreModel {
    /// What has become of a restore.
    enum Work: Equatable {
        case none
        case running(RestoreProgress?)
        case done(RestoreResult, URL)
        /// With the folder with what was restored until then, if there is one.
        case stopped(URL?)
        /// Why it did not work, and the folder with what was restored until then, if there is one.
        case failed(Explanation, URL?)

        /// The heading of the window.
        var title: String {
            switch self {
            case .none: ""
            case .running: "Restoring your files"
            case .done(.complete, _): "Your files are back"
            case .done(.incomplete, _): "Some files are missing or damaged"
            case .stopped: "The restore was stopped"
            case .failed: "The restore ran into a problem"
            }
        }
    }

    /// Newest first, or nil until they are there.
    private(set) var snapshots: [Snapshot]?
    private(set) var snapshot: Snapshot?
    /// The folder on the screen, as a full path.
    private(set) var folder = "/"
    /// What is in it, or nil until that is there.
    private(set) var items: [BackedUpItem]?
    /// Full paths.
    var selected: Set<String> = []
    private(set) var work: Work
    private(set) var problem: Explanation?
    /// Why some backups are missing from the list.
    private(set) var listProblem: Explanation?
    /// All versions of one file, if the user has asked for them. Only set from outside for pictures.
    var versions: VersionsModel?

    /// Whether the backup on the screen does not have the folder.
    private(set) var isFolderMissing = false
    /// Whether the item from Finder is outside everything that is backed up.
    private(set) var isItemOutside = false

    /// What was chosen in Finder, if the window was opened from there.
    @ObservationIgnored let item: FinderItem?
    /// What is backed up, if known. Only for the reason why something is in no backup.
    @ObservationIgnored private let selection: Selection?
    @ObservationIgnored let mac: any Mac
    @ObservationIgnored private let backups: any StoredBackups
    @ObservationIgnored private let clock: () -> Date
    @ObservationIgnored private var restoring: Task<Void, Never>?
    /// Whether the panel for the new folder is open. Finder can still call meanwhile.
    @ObservationIgnored private(set) var isChoosingPlace = false
    /// Whether the window was closed while a restore was running. Until it is opened again, nobody has seen the result.
    var isWindowClosed = false
    /// What the last restore was asked for.
    @ObservationIgnored private var requested: [String] = []

    /// - Parameters:
    ///   - item: what to show first.
    ///   - work: only for pictures of the window.
    init(
        backups: any StoredBackups, mac: any Mac, item: FinderItem? = nil,
        selection: Selection? = nil, work: Work = .none, clock: @escaping () -> Date = Date.init
    ) {
        self.item = item
        self.selection = selection
        self.work = work
        self.backups = backups
        self.mac = mac
        self.clock = clock
    }

    // MARK: Looking around

    /// Reads the list of backups and opens the newest one. For a file from Finder, all its versions are in front.
    func load() async {
        problem = nil
        listProblem = nil
        do {
            snapshots = try await backups.snapshots()
        } catch let error as UnreadableBackups where !error.others.isEmpty {
            // One damaged backup does not keep the user from restoring the others.
            snapshots = error.others
            listProblem = mac.explain(error)
        } catch {
            if !Task.isCancelled { problem = mac.explain(error) }
            return
        }
        guard let snapshots, let newest = snapshots.first else { return }
        if let item {
            // A folder around the home folder is not outside: what is in it is backed up.
            isItemOutside = !snapshots.contains {
                $0.paths.contains { item.path.isInside($0) || $0.isInside(item.path) }
            }
            if !isItemOutside {
                folder =
                    item.isFolder
                    ? item.path : (item.path as NSString).deletingLastPathComponent
                if !item.isFolder { showVersions(of: item.path, in: snapshots) }
            }
        }
        await open(newest)
    }

    /// Opens a backup, in the same folder as the one before.
    func open(_ snapshot: Snapshot) async {
        self.snapshot = snapshot
        let top = top ?? "/"
        await open(folder: folder.isInside(top) ? folder : top)
    }

    func open(folder: String) async {
        guard let snapshot else { return }
        self.folder = folder
        items = nil
        selected = []
        problem = nil
        isFolderMissing = false
        do {
            let items = try await backups.files(in: snapshot.id, folder: folder)
            // The user may have gone on meanwhile.
            guard self.snapshot?.id == snapshot.id, self.folder == folder else { return }
            self.items = items
        } catch {
            guard self.snapshot?.id == snapshot.id, self.folder == folder else { return }
            if case RestoreError.notInSnapshot = error {
                isFolderMissing = true
            } else if !Task.isCancelled {
                problem = explain(error)
            }
        }
    }

    /// The home folder of the Mac that was backed up, which can be another one.
    private var home: String { top ?? mac.home }

    /// A path, or a message with paths in it, as people know them.
    func short(_ text: String) -> String { shown(text, home: home) }

    private func explain(_ error: any Error) -> Explanation { Self.explain(error, home: home) }

    private static func explain(_ error: any Error, home: String) -> Explanation {
        let why = Explanation(error)
        return Explanation(
            shown(why.words, home: home), details: why.details.map { shown($0, home: home) })
    }

    /// The backed up folder that everything is in.
    private var top: String? {
        snapshot.flatMap { $0.paths.count == 1 ? $0.paths.first : nil }
    }

    /// The folders from the top to the one on the screen.
    var trail: [String] {
        let top = top ?? "/"
        var trail = [folder]
        while let last = trail.last, last != top, last != "/" {
            trail.append((last as NSString).deletingLastPathComponent)
        }
        return trail.reversed()
    }

    /// The name of a file or folder as Finder shows it.
    func name(of path: String) -> String {
        if path == home { return "Home folder" }
        if path == "/" { return "Everything" }
        if path == home + "/Library/Mobile Documents" { return "iCloud Drive and apps" }
        if path == home + "/Library/Mobile Documents/com~apple~CloudDocs" {
            return "iCloud Drive"
        }
        return (path as NSString).lastPathComponent
    }

    // MARK: Not found
    // Each names the destination, because the backups in another one can have it.

    /// What to say if ``isItemOutside``.
    func outsideText(source: String?) -> String {
        "“\(name(of: item?.path ?? folder))” is not in \(backups(in: source)), because it is outside the folders that are backed up."
    }

    /// What to say if ``isFolderMissing``.
    func missingFolderText(source: String?) -> String {
        let place = source.map { " on “\($0)”" } ?? ""
        return
            "This folder is not in this backup\(place). \(reasonMissing(folder)) Another backup may have it: choose one on the left."
    }

    /// What to say if a search has found no version of a file.
    func noVersionsText(of path: String, source: String?) -> String {
        let mayBeMissed =
            selection?.reasonLeftOut(path, home: home) == nil
            && snapshots?.contains { !$0.isComplete } == true
        return "No version of this file was found in \(backups(in: source)). \(reasonMissing(path))"
            + (mayBeMissed ? " Some backups are incomplete, so they may also have missed it." : "")
    }

    private func backups(in source: String?) -> String {
        source.map { "the backups on “\($0)”" } ?? "the backups"
    }

    private func reasonMissing(_ path: String) -> String {
        selection?.reasonLeftOut(path, home: home)
            ?? "It may be new, or had another name or place before."
    }

    // MARK: Versions

    /// The one selected file, if it is one.
    private var selectedFile: BackedUpItem? {
        guard selected.count == 1 else { return nil }
        return items?.first { selected.contains($0.path) && $0.kind == .file }
    }

    var canShowVersions: Bool { !isRunning && selectedFile != nil }

    func showVersions() {
        guard canShowVersions, let selectedFile, let snapshots else { return }
        showVersions(of: selectedFile.path, in: snapshots)
    }

    private func showVersions(of path: String, in snapshots: [Snapshot]) {
        versions = VersionsModel(path: path, backups: backups, snapshots: snapshots) {
            [home] in Self.explain($0, home: home)
        }
    }

    /// Goes back to the backups. A search that is still running ends.
    func closeVersions() { versions = nil }

    /// Asks where to, and restores the version that the user has chosen.
    func pickPlaceAndRestoreVersion() {
        guard !isRunning, let version = versions?.version else { return }
        pickPlaceAndRestore([version.file.path], from: version.snapshot)
    }

    // MARK: Restoring

    /// What would be restored: the selected items, or the whole folder on the screen.
    var toRestore: [String] { selected.isEmpty ? [folder] : selected.sorted() }

    var canRestore: Bool {
        !isRunning && snapshot != nil && items != nil
    }

    /// Asks where to, and begins.
    func pickPlaceAndRestore() {
        guard canRestore, let snapshot else { return }
        pickPlaceAndRestore(toRestore, from: snapshot)
    }

    private func pickPlaceAndRestore(_ paths: [String], from snapshot: Snapshot) {
        isChoosingPlace = true
        defer { isChoosingPlace = false }
        guard
            let place = mac.pickFolder(
                message: "Backfetch makes a new folder there. It never changes files that exist.",
                button: "Restore Here")
        else { return }
        // At once, so that nothing takes the window before the task begins.
        work = .running(nil)
        restoring = Task { await restore(paths, from: snapshot, into: place) }
    }

    func restore(_ paths: [String], from snapshot: Snapshot, into place: URL) async {
        let folder = place.appending(path: newFolderName(), directoryHint: .isDirectory)
        work = .running(nil)
        requested = paths
        problem = nil
        do {
            let result = try await backups.restore(paths, from: snapshot.id, into: folder) {
                progress in
                Task { @MainActor in
                    // The last report can arrive after the end.
                    if self.isRunning { self.work = .running(progress) }
                }
            }
            work = .done(result, result.location(for: folder))
        } catch {
            var partial: URL?
            if case RestoreError.notEnoughSpace(_, _, let folder) = error { partial = folder }
            if Task.isCancelled {
                let unfinished = RestoreResult.unfinished(folder)
                let exists = FileManager.default.fileExists(atPath: unfinished.path)
                work = .stopped(exists ? unfinished : nil)
            } else {
                work = .failed(explain(error), partial)
            }
        }
        if isWindowClosed, let notice { await mac.notify(notice) }
    }

    /// What to say about the result while the window is closed. Nil if the user knows it.
    private var notice: Notice? {
        let text: String
        switch work {
        case .none, .running, .stopped: return nil
        case .done(.complete, let folder):
            text =
                "They are in the folder “\(folder.lastPathComponent)”."
                + (doubt.map { " \($0)" } ?? "")
        case .done(.incomplete, let folder):
            text =
                "What worked is in the folder “\(folder.lastPathComponent)”, and your backups were not changed. To see which files are meant, open “Restore” in the Backfetch menu."
        case .failed(let reason, _): text = reason.words
        }
        return Notice(title: work.title, text: text, isAboutRestore: true)
    }

    /// Ends the restore. What is already there stays.
    func stop() { restoring?.cancel() }

    var isRunning: Bool {
        guard case .running = work else { return false }
        return true
    }

    /// Whether files can be missing although everything in the backup was restored. No other backup can be
    /// opened before the result is closed. A single version of a file is not missing anything.
    var isFromIncompleteBackup: Bool { versions == nil && snapshot?.isComplete == false }

    /// What to add for the user although everything was restored. Nil if there is nothing.
    var doubt: String? {
        if isFromIncompleteBackup {
            return "But this backup is incomplete. If something is missing, look in another one."
        }
        return versions?.version?.mayBeUnusable == true ? VersionsModel.mayBeUnusable : nil
    }

    /// Shows what was restored. It can be many folders deep in the new one.
    func showInFinder(_ folder: URL) {
        let items = requested.map { URL(filePath: folder.path + $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        mac.showInFinder(items.isEmpty ? [folder] : items)
    }

    /// Goes back to the list.
    func closeResult() {
        if !isRunning { work = .none }
    }

    /// With the seconds, so that two restores do not want the same folder.
    private func newFolderName() -> String {
        let format = Date.VerbatimFormatStyle(
            format: """
                \(year: .defaultDigits)-\(month: .twoDigits)-\(day: .twoDigits) at \
                \(hour: .twoDigits(clock: .twentyFourHour, hourCycle: .zeroBased)).\(minute: .twoDigits).\
                \(second: .twoDigits)
                """, timeZone: .current, calendar: Calendar(identifier: .gregorian))
        return "Restored by Backfetch \(clock().formatted(format))"
    }
}
