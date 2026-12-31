import BackfetchCore
import Foundation
import Observation

/// Changing how Backfetch gets to the backups of one server or cloud storage. The backups stay where they are.
@MainActor @Observable
final class LoginModel {
    let destination: DestinationModel
    /// The folder in it cannot be changed.
    var server: ServerForm {
        // What was confirmed was the key of another server.
        didSet { if server.address != oldValue.address { newServerKey = nil } }
    }
    var s3KeyID = ""
    var s3Secret = ""
    /// Only if macOS no longer lets Backfetch read the recovery key either.
    var typedKey = ""
    /// The public SSH key of Backfetch. Nil until it is known.
    private(set) var ourKey: String?
    /// What the server has shown, if it is not the key that the user has confirmed before.
    private(set) var newServerKey: SSHHostKey? { didSet { isServerConfirmed = false } }
    /// Whether the user has compared its fingerprint.
    var isServerConfirmed = false
    /// Whether the new login is saved, and the printed recovery sheet names the old server.
    private(set) var isSheetOutdated = false
    private(set) var isBusy = false
    private(set) var problem: Explanation?

    @ObservationIgnored private let app: AppModel
    @ObservationIgnored private let show: (LoginModel?) -> Void
    @ObservationIgnored private var work: Task<Void, Never>?

    /// - Parameter show: called with this model to show its page, and with nil to close it.
    init(_ destination: DestinationModel, in app: AppModel, show: @escaping (LoginModel?) -> Void) {
        self.destination = destination
        self.app = app
        self.show = show
        server =
            if case .sftp(let server) = destination.saved.destination {
                ServerForm(
                    host: server.host, port: "\(server.port)", user: server.user, path: server.path
                )
            } else { ServerForm() }
    }

    // MARK: The SSH key

    func loadOurKey() async {
        guard case .sftp = destination.saved.destination, ourKey == nil else { return }
        do {
            ourKey = try await app.backend.sshKey()
        } catch {
            if !Task.isCancelled { problem = app.mac.explain(error) }
        }
    }

    func copyOurKey() {
        guard let ourKey else { return }
        app.mac.copy(ourKey, isSecret: false)
    }

    // MARK: Saving

    var canSave: Bool {
        if isBusy { return false }
        return switch destination.saved.destination {
        case .folder: false
        case .sftp: server.isFilled && (newServerKey == nil || isServerConfirmed)
        case .s3: !trimmed(s3KeyID).isEmpty && !trimmed(s3Secret).isEmpty
        }
    }

    func start() { work = Task { await save() } }

    /// Then backs up there, because the last backup has probably failed without it.
    func save() async {
        guard canSave else { return }
        isBusy = true
        problem = nil
        let old = destination.saved.destination
        do {
            let key = trimmed(typedKey).isEmpty ? nil : try RecoveryKey(typed: typedKey)
            guard let login = try await newLogin(for: old) else {
                isBusy = false
                return
            }
            try Task.checkCancellation()
            try await destination.backend.changeLogin(to: login, key: key)
            // Also if the page was closed at the last moment: the sheet matters all the same.
            if case .sftp(let new) = login, case .sftp(let old) = old {
                isSheetOutdated = (new.host, new.port, new.user) != (old.host, old.port, old.user)
            }
            forget()
        } catch {
            isBusy = false
            if !Task.isCancelled { problem = app.mac.explain(error) }
            return
        }
        // It is saved. So this goes on even if the page was closed at the last moment.
        let isClosed = Task.isCancelled
        await Task {
            // The new address comes from the settings.
            await app.refresh()
            isBusy = false
            if isSheetOutdated { show(self) } else if !isClosed { show(nil) }
            await destination.backUpNow()
        }.value
    }

    /// Nil if the user first has to compare the key of the server.
    private func newLogin(for destination: Destination) async throws -> NewLogin? {
        switch destination {
        case .folder: return nil
        case .s3: return .s3(S3Keys(id: trimmed(s3KeyID), secret: trimmed(s3Secret)))
        case .sftp(let old):
            let port = try server.portNumber()
            var hostKey = old.hostKey
            if let newServerKey, isServerConfirmed {
                // Not asked for again: somebody else could answer now.
                hostKey = newServerKey
            } else {
                let shown = try await app.backend.sshKeys(host: server.address.host, port: port)
                try Task.checkCancellation()
                if shown.server != hostKey {
                    newServerKey = shown.server
                    return nil
                }
            }
            return .sftp(
                try .init(
                    user: trimmed(server.user), host: server.address.host, port: port,
                    path: old.path, hostKey: hostKey))
        }
    }

    private func forget() {
        s3KeyID = ""
        s3Secret = ""
        typedKey = ""
    }

    /// Closes the page and keeps nothing of it. If a login is just being tried, that ends, and nothing is saved.
    func close() {
        work?.cancel()
        forget()
        show(nil)
    }
}
