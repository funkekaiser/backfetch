import BackfetchCore
import Foundation
import Observation

/// What each destination has for itself in the settings window.
@MainActor @Observable
final class DestinationSettings: Identifiable {
    let destination: DestinationModel
    private(set) var problem: String?
    private(set) var isBusy = false
    /// The sheet with the key. Only here while it is on the screen.
    private(set) var sheet: RecoverySheet?
    /// What is typed as the new size limit, while its page is open.
    var newSizeLimit: SizeLimitForm?
    /// Whether the size of the files is being added up for it.
    private(set) var isMeasuring = false
    /// Whether the login is being typed in again.
    var isEnteringLogin = false
    var s3KeyID = ""
    var s3Secret = ""
    /// Only if macOS no longer lets Backfetch read the recovery key either.
    var typedKey = ""

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private var measuring: Task<Void, Never>?

    init(_ destination: DestinationModel, in app: AppModel) {
        self.destination = destination
        self.app = app
    }

    nonisolated var id: UUID { destination.id }

    private func perform(_ action: () async throws -> Void) async {
        isBusy = true
        problem = nil
        defer { isBusy = false }
        do {
            try await action()
        } catch {
            if !Task.isCancelled { problem = app.mac.words(for: error) }
        }
    }

    // MARK: Size limit

    /// A disk is its own limit.
    var needsSizeLimit: Bool { !destination.saved.destination.isDisk }

    var sizeLimit: Int64? { destination.saved.sizeLimit }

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
                // As it is saved now, because another window may have changed it.
                let selection = try await app.backend.settings()?.selection
                size = .success(try await app.backend.filesSize(selection ?? Selection()).bytes)
            } catch {
                size = .failure(error)
            }
            // The page was closed, and maybe opened again.
            if Task.isCancelled { return }
            isMeasuring = false
            switch size {
            case .success(let size): newSizeLimit?.measured(size)
            case .failure(let error): problem = app.mac.words(for: error)
            }
        }
    }

    var canSaveSizeLimit: Bool { !isBusy && newSizeLimit?.bytes != nil }

    func saveSizeLimit() async {
        guard canSaveSizeLimit, let bytes = newSizeLimit?.bytes else { return }
        await perform {
            try await self.destination.backend.setSizeLimit(bytes)
            // The new one comes from the settings.
            await self.app.refresh()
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

    // MARK: Recovery sheet

    /// macOS asks for Touch ID or the password first.
    func showSheet() async {
        await perform { self.sheet = try await self.destination.backend.recoverySheet() }
    }

    func hideSheet() { sheet = nil }

    func printSheet() {
        guard let sheet, app.mac.print(sheet) else { return }
        hideSheet()
    }

    func copyKey() {
        guard let sheet else { return }
        app.mac.copy(sheet.key.text, isSecret: true)
    }

    // MARK: Login

    /// Only cloud storage has one that can be typed in again. For a server, there is the SSH key.
    var hasS3Login: Bool {
        guard case .s3 = destination.saved.destination else { return false }
        return true
    }

    var canSaveLogin: Bool {
        !isBusy && !trimmed(s3KeyID).isEmpty && !trimmed(s3Secret).isEmpty
    }

    /// Then backs up there, because the last backup has probably failed without it.
    func saveLogin() async {
        guard canSaveLogin else { return }
        await perform {
            let key = trimmed(self.typedKey).isEmpty ? nil : try RecoveryKey(typed: self.typedKey)
            try await self.destination.backend.enterKeysAgain(
                key, s3Keys: S3Keys(id: trimmed(self.s3KeyID), secret: trimmed(self.s3Secret)))
            self.forgetLogin()
        }
        if problem == nil { await destination.backUpNow() }
    }

    /// Closes the page for typing in the login, and keeps nothing of it.
    func forgetLogin() {
        guard isEnteringLogin else { return }
        isEnteringLogin = false
        typedKey = ""
        s3KeyID = ""
        s3Secret = ""
        problem = nil
    }
}

/// Which destination is chosen in the settings window.
@MainActor @Observable
final class DestinationChoice {
    var id: UUID?
    private(set) var settings: DestinationSettings?

    /// Call it when another one is chosen, or when the list has changed.
    func update(_ app: AppModel) {
        // With only one, its details are always there.
        if let only = app.only { id = only.id }
        guard let chosen = app.destinations.first(where: { $0.id == id }) else {
            (id, settings) = (nil, nil)
            return
        }
        // What is being typed stays.
        if settings?.destination !== chosen { settings = DestinationSettings(chosen, in: app) }
    }
}
