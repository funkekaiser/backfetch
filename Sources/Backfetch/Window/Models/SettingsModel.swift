import BackfetchCore
import Foundation
import Observation

/// The settings window, and leaving out files that were missed.
@MainActor @Observable
final class SettingsModel {
    private(set) var settings: PlaceSettings?
    private(set) var problem: String?
    private(set) var isBusy = false
    /// Whether macOS is asking about folders. That ends with ``stopAsking()``.
    private(set) var isAskingForFolders = false
    /// The sheet with the key. Only here while it is on the screen.
    private(set) var sheet: RecoverySheet?
    /// Whether the keys are being typed in again.
    var isEnteringKeys = false
    var typedKey = ""
    var s3KeyID = ""
    var s3Secret = ""
    /// What is typed as the new size limit, while its page is open.
    var newSizeLimit: SizeLimitForm?
    /// Whether the size of the files is being added up for it.
    private(set) var isMeasuring = false

    @ObservationIgnored let mac: any Mac
    @ObservationIgnored private let backend: any PlaceBackend
    @ObservationIgnored private var asking: Task<Void, Never>?
    @ObservationIgnored private var measuring: Task<Void, Never>?

    init(backend: any PlaceBackend, mac: any Mac) {
        self.backend = backend
        self.mac = mac
    }

    func load() async {
        await perform { self.settings = try await self.backend.settings() }
    }

    private func perform(_ action: () async throws -> Void) async {
        isBusy = true
        problem = nil
        defer { isBusy = false }
        do {
            try await action()
        } catch {
            if !Task.isCancelled { problem = mac.words(for: error) }
        }
    }

    // MARK: What is backed up

    var scope: Selection.Scope { settings?.selection?.scope ?? .myFiles }

    /// Saves the choice, then lets macOS ask its questions now and not during a backup.
    func setScope(_ scope: Selection.Scope) async {
        guard settings != nil, scope != self.scope else { return }
        await change { $0.scope = scope }
        guard problem == nil else { return }
        isAskingForFolders = true
        defer { isAskingForFolders = false }
        let task = Task {
            await perform {
                let access = try await self.backend.askForFolders(scope)
                let blocked = self.settings?.selection?.blocked(in: access) ?? []
                if !blocked.isEmpty {
                    throw CannotOpen(paths: blocked.map { self.mac.short($0.path) })
                }
            }
        }
        asking = task
        await task.value
    }

    /// The choice stays, and a backup asks again.
    func stopAsking() { asking?.cancel() }

    private struct CannotOpen: Error, CustomStringConvertible {
        var paths: [String]
        var description: String {
            let names = paths.prefix(3).map { "“\($0)”" }.joined(separator: ", ")
            let others = paths.count > 3 ? " and \(paths.count - 3) more" : ""
            return """
                Backfetch cannot open \(names)\(others). Until you allow it in System Settings under “Privacy & \
                Security” or leave this out, no backup will be complete.
                """
        }
    }

    // MARK: Leaving out

    var leftOut: [String] { settings?.selection?.leftOut ?? [] }

    func pickItemsToLeaveOut() async {
        await leaveOut(
            mac.pickItems(
                message: "Choose files and folders that are not backed up from now on.",
                button: "Leave Out"))
    }

    func leaveOut(_ urls: [URL]) async {
        await leaveOut(paths: urls.map { $0.path(percentEncoded: false) })
    }

    func leaveOut(paths: [String]) async {
        guard !paths.isEmpty else { return }
        await change { selection in
            for path in paths { try selection.leaveOut(path, home: self.mac.home) }
        }
    }

    func include(_ paths: Set<String>) async {
        guard !paths.isEmpty else { return }
        await change { selection in for path in paths { selection.include(path) } }
    }

    /// Changes what is saved now, because another window may have changed it too. All or nothing.
    private func change(_ edit: (inout Selection) throws -> Void) async {
        await perform {
            guard var settings = try await self.backend.settings(),
                var selection = settings.selection
            else { throw CannotChange() }
            try edit(&selection)
            try await self.backend.change(selection)
            settings.selection = selection
            self.settings = settings
        }
    }

    private struct CannotChange: Error, CustomStringConvertible {
        var description: String { "Backfetch is not set up, so there is nothing to change." }
    }

    /// What Backfetch leaves out by itself, with each reason once.
    var builtIn: [(reason: String, paths: [String])] {
        var groups: [(reason: String, paths: [String])] = []
        for item in DefaultExclusion.all(home: mac.home) {
            let path = mac.short(item.exclusion.rawValue)
            if let index = groups.firstIndex(where: { $0.reason == item.reason }) {
                groups[index].paths.append(path)
            } else {
                groups.append((item.reason, [path]))
            }
        }
        return groups
    }

    // MARK: Size limit

    /// A disk is its own limit.
    var needsSizeLimit: Bool { settings.map { !$0.destination.isDisk } ?? false }

    var sizeLimit: Int64? { settings?.sizeLimit }

    /// Opens the page for the limit, and measures the files for a suggestion or a warning.
    func editSizeLimit() {
        newSizeLimit = SizeLimitForm(current: sizeLimit)
        measureFiles()
    }

    /// Nothing has to wait for this, and it can fail: the user can type a limit all the same.
    func measureFiles() {
        measuring?.cancel()
        problem = nil
        isMeasuring = true
        measuring = Task {
            let size: Result<Int64, any Error>
            do {
                // As it is saved now, because another window or the other place may have changed it.
                let selection = try await backend.settings()?.selection
                size = .success(try await backend.filesSize(selection ?? Selection()))
            } catch {
                size = .failure(error)
            }
            // The page was closed, and maybe opened again.
            if Task.isCancelled { return }
            isMeasuring = false
            switch size {
            case .success(let size): newSizeLimit?.measured(size)
            case .failure(let error): problem = mac.words(for: error)
            }
        }
    }

    var canSaveSizeLimit: Bool { !isBusy && newSizeLimit?.bytes != nil }

    func saveSizeLimit() async {
        guard canSaveSizeLimit, let bytes = newSizeLimit?.bytes else { return }
        await perform {
            try await self.backend.setSizeLimit(bytes)
            self.settings?.sizeLimit = bytes
            self.closeSizeLimit()
        }
    }

    /// Closes the page without saving.
    func closeSizeLimit() {
        guard newSizeLimit != nil else { return }
        measuring?.cancel()
        isMeasuring = false
        newSizeLimit = nil
        problem = nil
    }

    // MARK: Other settings

    var opensAtLogin: Bool { settings?.opensAtLogin ?? true }

    func setOpensAtLogin(_ isOn: Bool) async {
        await perform {
            try await self.backend.setOpensAtLogin(isOn)
            self.settings?.opensAtLogin = isOn
        }
    }

    /// macOS asks for Touch ID or the password first.
    func showSheet() async {
        await perform { self.sheet = try await self.backend.recoverySheet(forSetup: false) }
    }

    func hideSheet() { sheet = nil }

    func printSheet() {
        guard let sheet, mac.print(sheet) else { return }
        hideSheet()
    }

    var needsS3Keys: Bool {
        guard case .s3 = settings?.destination else { return false }
        return true
    }

    var canSaveKeys: Bool {
        !isBusy && !typedKey.isEmpty
            && (!needsS3Keys || !(trimmed(s3KeyID).isEmpty || trimmed(s3Secret).isEmpty))
    }

    /// Then backs up to this place, because the last backup has probably failed without the key.
    func saveKeys(for app: AppModel) async {
        guard canSaveKeys else { return }
        await perform {
            let keys =
                self.needsS3Keys
                ? S3Keys(id: trimmed(self.s3KeyID), secret: trimmed(self.s3Secret)) : nil
            try await self.backend.enterKeysAgain(RecoveryKey(typed: self.typedKey), s3Keys: keys)
            self.forgetKeys()
        }
        if problem == nil { await app.backUpNow() }
    }

    /// Closes the page for typing in the keys, and keeps none.
    func forgetKeys() {
        guard isEnteringKeys else { return }
        isEnteringKeys = false
        typedKey = ""
        s3KeyID = ""
        s3Secret = ""
        problem = nil
    }
}

extension Selection {
    /// The folders that stand in the way of a complete backup.
    func blocked(in access: [FolderAccess]) -> [FolderAccess] {
        access.filter { folder in
            folder.answer != .allowed
                && !leftOut.contains { folder.path == $0 || folder.path.hasPrefix($0 + "/") }
        }
    }
}

extension Mac {
    /// A path, or a message with paths in it, as people know them.
    func short(_ text: String) -> String { shown(text, home: home) }

    /// Turns an error into words for the user, with the paths as people know them.
    func words(for error: any Error) -> String { short(Backfetch.words(for: error)) }
}
