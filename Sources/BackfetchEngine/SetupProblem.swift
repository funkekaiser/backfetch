import BackfetchCore
import Darwin
import Foundation

/// Why setup cannot go on, with an explanation for the user.
struct SetupProblem: DetailedError, Equatable {
    /// What is wrong and what to do about it.
    let description: String
    /// What macOS said.
    let details: String?

    init(_ description: String, details: String? = nil) {
        self.description = description
        self.details = details
    }

    static let noDestination = SetupProblem("First choose where the backups go.")
    static let diskIsGone = SetupProblem(
        "This disk is no longer connected. Connect it and choose the folder again.")
    static let notWritable = SetupProblem(
        "Nothing can be saved in this folder. Choose one that you are allowed to change.")
    static let unfinishedRepository = SetupProblem(
        "This folder contains a part of a backup that cannot be used. It was not changed. Choose another, "
            + "empty folder.")

    static let noBackup = SetupProblem(
        "There is no backup in this location. Compare it with your recovery sheet. On a disk, choose the "
            + "backup folder itself, which contains a file named “config”.")

    static let wrongKey = SetupProblem(
        "This key does not open the backups in this place. They were not changed. Compare it with your recovery sheet, "
            + "and check that the sheet is for this place.")

    static let changedMeanwhile = SetupProblem(
        "The recovery key was changed meanwhile, so nothing was saved. Please try again."
    )

    static let otherChoiceMeanwhile = SetupProblem(
        "Nothing was saved, because what to back up was set differently in the settings meanwhile. Close this window, "
            + "check the choice in Settings, and add the location again.")

    static let savedKeyDoesNotFit = SetupProblem(
        "The recovery key in the keychain does not open the backups in this location, so it is not shown. "
            + "Your recovery sheet has the right one. Enter it again in Settings.")

    static let cannotLeaveOutMore = SetupProblem(
        "Nothing was saved, because nothing more can be left out here. Your settings have a fixed list of files. Go back, "
            + "and take off the list what you have added.")

    static let diskNeedsNoLimit = SetupProblem(
        "These backups go to a disk. It needs no size limit, because the disk itself is the limit."
    )

    static func noAccess(_ failure: POSIXFailure) -> SetupProblem {
        switch failure.code {
        case ENOSPC, EDQUOT: diskIsFull(details: failure.words)
        case ENOENT:
            SetupProblem(
                "Backfetch does not find this folder. If it is on another disk, connect that. Then choose the "
                    + "folder again.", details: failure.words)
        case EROFS:
            SetupProblem(
                "Nothing can be saved here, because macOS can only read this disk. Choose another folder or disk.",
                details: failure.words)
        default:
            SetupProblem(
                "Backfetch cannot use this folder. Choose another one, or allow access in System Settings under "
                    + "Privacy & Security.", details: failure.words)
        }
    }

    static func diskIsFull(details: String? = nil) -> SetupProblem {
        SetupProblem(
            "This disk is full, so there is no room for backups. Nothing was changed. Choose another disk. Or make room: "
                + "\(FullDisk.makeSpace) Then try again.", details: details)
    }

    static let missingKey = SetupProblem(
        "The recovery key is no longer in the keychain. Enter it again in Settings first, so that all locations "
            + "have the same one. It is on your recovery sheet.")

    static func unreadableKey(_ failure: KeychainFailure) -> SetupProblem {
        SetupProblem(
            "There is a recovery key from an earlier setup, but Backfetch cannot read it. "
                + "Unlock the login keychain and try again. If that does not help, "
                + "enter the key again in Settings. If you have no backup location there, "
                + "open the app Keychain Access, delete the entry “Backfetch” with the account "
                + "“\(SecretName.recoveryKey)”, and set up Backfetch again. Backups made with the old key can "
                + "then only be opened with its recovery sheet.", details: failure.details)
    }
}
