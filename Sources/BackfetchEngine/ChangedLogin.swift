import BackfetchCore
import Foundation

/// Changes the login of a destination in the list, see ``DestinationBackend/changeLogin(to:key:)``.
///
/// Saving the settings is the one step that decides, for all kinds of destinations alike. The secrets of the new login are
/// in the keychain before that, next to the old ones, and the old ones go after it. So wherever this is cut short, one whole
/// login counts.
extension Setup {
    func changeLogin(of id: UUID, to login: NewLogin, key: RecoveryKey?) async throws {
        try await onOwnThread { shouldStop in
            // First, so that no folder is made for a destination that is not in the list.
            _ = try self.saved.listed(id)
            // A backup starts restic several times, always with the login that it began with. While this shares the lock, none
            // can begin, and nobody takes it for a backup.
            try BackupLock.withoutJob(in: self.saved.createStore(of: id)) {
                let (settings, old) = try self.saved.listed(id)
                let (destination, secrets) = try Self.parts(of: login, for: old.destination)
                let text = try (key ?? self.savedKey()).text
                var new = old
                new.destination = destination
                var connection = try self.connection(
                    to: destination, secrets.merging([SecretName.recoveryKey: text]) { $1 })
                connection.shouldStop = shouldStop
                try Self.tryOut(connection, settings.configuration(for: new))
                // The user no longer wants it. From here on, it only takes a moment.
                if shouldStop() != nil { throw CancellationError() }
                try SavedSettings.changing.withLock { _ in
                    guard try self.saved.listed(id).1 == old,
                        try key != nil || self.savedKey().text == text
                    else { throw SetupProblem.loginChangedMeanwhile }
                    if destination != old.destination { try self.makeCheckDue(for: id) }
                    if let key { try self.replaceKey(with: key) }
                    try self.save(secrets, destination, inPlaceOf: old)
                }
            }
        }
    }

    /// Where the backups are now, and the secrets for it.
    private static func parts(
        of login: NewLogin, for old: Destination
    ) throws -> (Destination, secrets: [String: String]) {
        switch (login, old) {
        case (.sftp(let server), .sftp): (.sftp(server), [:])
        case (.s3(let keys), .s3): (old, try secrets(keys))
        case (.sftp, _), (.s3, _): throw SetupProblem.otherKindOfLogin
        }
    }

    /// Returns if the backups from before are there and can be changed. Leaves nothing behind.
    private static func tryOut(_ connection: Connection, _ configuration: Configuration) throws {
        do {
            // Only for a disk, it can be nil.
            guard let repository = try connection.repository(for: configuration) else {
                throw DestinationNotConnected()
            }
            var stoppable = repository
            stoppable.shouldStop = connection.shouldStop
            try stoppable.refuseReadOnly()
        } catch RepositoryError.restic(.noRepository, _) {
            throw SetupProblem.noBackupsWithLogin
        } catch RepositoryError.restic(.wrongPassword, _) {
            throw SetupProblem.keyDoesNotFitWithLogin
        } catch is WrongRepository {
            throw SetupProblem.otherBackupsWithLogin
        }
    }

    /// The ID shows that these are the same backups, but not that a copy on a new server has all of them. restic would rely
    /// on what is missing, so the next backup is checked before it counts as complete.
    private func makeCheckDue(for id: UUID) throws {
        let store = try saved.createStore(of: id)
        do {
            guard var status = try store.read(Status.self, from: FileName.status) else { return }
            status.makeTidyUpDue()
            try store.write(status, to: FileName.status)
        } catch is UnreadableFile {
            // The next backup begins with an empty one, and then checks too.
        }
    }

    private func save(
        _ secrets: [String: String], _ destination: Destination, inPlaceOf old: SavedDestination
    ) throws {
        let wasSecond = old.hasLoginInSecondPlace == true
        // Without secrets, nothing in the keychain changes.
        let isSecond = secrets.isEmpty ? wasSecond : !wasSecond
        let entries = installation.secrets.entries(of: old.id, isSecond: isSecond)
        do {
            if isSecond != wasSecond {
                // One can be left there from a change that was cut short.
                try installation.secrets.removeLogin(of: old.id, isSecond: isSecond)
                for (name, secret) in secrets { try entries.add(secret, for: name) }
            }
            var settings = try saved.listed(old.id).0
            settings.changeLogin(of: old.id, to: destination, isInSecondPlace: isSecond)
            try saved.save(settings)
        } catch {
            // The new settings can count even so, if only waiting for the disk of this Mac has failed.
            if isSecond != wasSecond, (try? saved.listed(old.id).1) == old {
                try? installation.secrets.removeLogin(of: old.id, isSecond: isSecond)
            }
            throw error
        }
        if isSecond != wasSecond {
            // If this fails, nothing uses it any more. The next change removes it, or the end of the destination.
            try? installation.secrets.removeLogin(of: old.id, isSecond: wasSecond)
        }
    }
}

extension SetupProblem {
    private static let oldLoginStays = "Nothing was changed, and the old login is still saved."

    static let otherKindOfLogin = SetupProblem(
        "This login is for another kind of backup location. \(oldLoginStays) Close this window and try again."
    )

    static let loginChangedMeanwhile = SetupProblem(
        "The settings were changed meanwhile, so the new login was not saved. Please try again.")

    static let noBackupsWithLogin = SetupProblem(
        "Your backups are not in the place that this login leads to. \(oldLoginStays) Check what you have entered. The backups "
            + "have to be in the same folder as before.\n\nOn a server, a folder that does not begin with “/” is in the home "
            + "folder of the user. So for another user, it is another folder.")

    static let keyDoesNotFitWithLogin = SetupProblem(
        "There are backups in the place that this login leads to, but the recovery key does not open them. \(oldLoginStays) "
            + "Check what you have entered.")

    static let otherBackupsWithLogin = SetupProblem(
        "There are other backups in the place that this login leads to. \(oldLoginStays) Check what you have entered."
    )
}
