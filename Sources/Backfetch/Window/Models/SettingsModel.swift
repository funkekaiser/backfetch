import BackfetchCore
import Foundation
import Observation

/// What all destinations share in the settings window, and leaving out files that were missed. The settings themselves
/// are those of the ``AppModel``, so that no two windows can contradict each other.
@MainActor @Observable
final class SettingsModel {
    private(set) var problem: Explanation?
    private(set) var isBusy = false
    /// Whether macOS is asking about folders. That ends with ``stopAsking()``.
    private(set) var isAskingForFolders = false
    /// Whether the recovery key is being typed in again.
    var isEnteringKey = false
    var typedKey = ""

    @ObservationIgnored let app: AppModel
    @ObservationIgnored private var asking: Task<Void, Never>?

    init(_ app: AppModel) { self.app = app }

    var mac: any Mac { app.mac }
    private var settings: BackupSettings? { app.settings }

    private func perform(_ action: () async throws -> Void) async {
        isBusy = true
        problem = nil
        defer { isBusy = false }
        do {
            try await action()
        } catch {
            if !Task.isCancelled { problem = mac.explain(error) }
        }
    }

    // MARK: What is backed up

    /// Mail, Messages and the data of other apps.
    var includesAppData: Bool { settings?.selection?.includesAppData ?? false }

    /// Saves the choice. If more is backed up now, macOS then asks its questions, and not only during a backup.
    func setAppData(_ isOn: Bool) async {
        guard settings != nil, isOn != includesAppData else { return }
        await change { $0.includesAppData = isOn }
        guard problem == nil, isOn else { return }
        isAskingForFolders = true
        defer { isAskingForFolders = false }
        let task = Task {
            await perform {
                let access = try await self.app.backend.askForFolders([.appData])
                let blocked =
                    self.settings?.selection?.blocked(in: access, home: self.mac.home) ?? []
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
        await leaveOut(mac.pickItemsToLeaveOut())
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
            guard var selection = try await self.app.backend.settings()?.selection
            else { throw CannotChange() }
            try edit(&selection)
            try await self.app.backend.change(selection)
            await self.app.refresh()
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

    // MARK: Other settings

    var opensAtLogin: Bool { settings?.opensAtLogin ?? true }

    func setOpensAtLogin(_ isOn: Bool) async {
        await perform {
            try await self.app.backend.setOpensAtLogin(isOn)
            // Before the switch can be used again, so that it does not jump back.
            await self.app.refresh()
        }
    }

    // MARK: The recovery key

    var canSaveKey: Bool { !isBusy && !trimmed(typedKey).isEmpty }

    /// Saves the key for all if it opens the backups in one of the destinations: all have the same. Then backs up,
    /// because the last backups have probably failed without it.
    func saveKey() async {
        guard canSaveKey else { return }
        await perform {
            let key = try RecoveryKey(typed: self.typedKey)
            var problems: [any Error] = []
            for destination in self.app.destinations {
                do {
                    try await destination.backend.enterKeysAgain(key, s3Keys: nil)
                    return self.forgetKey()
                } catch {
                    try Task.checkCancellation()
                    problems.append(error)
                }
            }
            // That a disk is not connected says nothing about the key.
            throw problems.first { !($0 is DestinationNotConnected) } ?? problems.first
                ?? UnknownDestination()
        }
        if problem == nil { await app.backUpNow() }
    }

    /// Closes the page for typing in the key, and does not keep it.
    func forgetKey() {
        guard isEnteringKey else { return }
        isEnteringKey = false
        typedKey = ""
        problem = nil
    }
}

extension Selection {
    var includesAppData: Bool {
        get { parts.contains(.appData) }
        set { if newValue { parts.insert(.appData) } else { parts.remove(.appData) } }
    }

    /// The folders that stand in the way of a complete backup.
    func blocked(in access: [FolderAccess], home: String) -> [FolderAccess] {
        access.filter { $0.answer != .allowed && reasonLeftOut($0.path, home: home) == nil }
    }
}

extension Mac {
    /// Lets the user choose what is left out. Empty if they cancel.
    func pickItemsToLeaveOut() -> [URL] {
        pickItems(
            message: "Choose files and folders that are not backed up from now on.",
            button: "Leave Out")
    }

    /// A path, or a message with paths in it, as people know them.
    func short(_ text: String) -> String { shown(text, home: home) }

    /// Turns an error into words for the user, with the paths as people know them.
    func explain(_ error: any Error) -> Explanation {
        let why = Explanation(error)
        return Explanation(short(why.words), details: why.details.map(short))
    }
}
