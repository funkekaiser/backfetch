import BackfetchCore
import Foundation
import Observation

/// What each destination has for itself in the settings window.
@MainActor @Observable
final class DestinationSettings: Identifiable {
    let destination: DestinationModel
    private(set) var problem: Explanation?
    private(set) var isBusy = false
    /// The sheet with the key. Only here while it is on the screen.
    private(set) var sheet: RecoverySheet?
    /// What is typed as the new size limit, while its page is open.
    var newSizeLimit: SizeLimitForm?
    /// Whether the size of the files is being added up for it.
    private(set) var isMeasuring = false
    /// The page for changing the login, while it is open.
    private(set) var login: LoginModel?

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
            if !Task.isCancelled { problem = app.mac.explain(error) }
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
            case .failure(let error): problem = app.mac.explain(error)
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

    /// Opens the page for changing it.
    func editLogin() {
        login = LoginModel(destination, in: app) { [weak self] in self?.login = $0 }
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
