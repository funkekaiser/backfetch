import Foundation

/// A program still uses the volume with the backups.
public struct BackupsInUse: Error, Equatable, CustomStringConvertible {
    /// The name of the volume.
    public var volume: String
    /// The app, if it is one that the user knows.
    public var program: String?

    /// Creates the error.
    public init(volume: String, program: String?) {
        self.volume = volume
        self.program = program
    }

    /// What happened, without what to do.
    public var event: String {
        "\(program.map { "“\($0)”" } ?? "Another program") still has something from “\(volume)” open."
    }

    /// For the user.
    public var description: String { "\(event) Close it there, then try again." }
}

/// There is nothing to browse, because no backup was finished yet. Nothing is wrong.
public struct NoBackupsYet: Error, Equatable, CustomStringConvertible {
    /// Creates the error.
    public init() {}

    /// For the user.
    public var description: String {
        "There are no backups in this location yet. Try again once the first one is finished."
    }
}

/// Why the backups cannot be shown in Finder.
public struct BrowseProblem: DetailedError, Equatable {
    /// For the user: what happened, and what to do.
    public var description: String
    /// The words of restic or macOS, only for whoever wants to see them.
    public var details: String?
    /// Whether the recovery key or the login has to be entered again.
    public var needsKeys: Bool
    /// Whether only the guide for damaged backups helps.
    public var needsRepair: Bool

    /// Creates the error with the words for another one.
    public init(_ error: any Error, needsKeys: Bool = false, needsRepair: Bool = false) {
        let why = Explanation(error)
        self.init(
            why.words, details: why.details, needsKeys: needsKeys, needsRepair: needsRepair)
    }

    /// Creates the error.
    public init(
        _ description: String, details: String? = nil, needsKeys: Bool = false,
        needsRepair: Bool = false
    ) {
        self.description = description
        self.details = details
        self.needsKeys = needsKeys
        self.needsRepair = needsRepair
    }
}

/// The settings cannot be read, so there are no backups until setup is done again.
public struct DamagedSettings: Error, Equatable, CustomStringConvertible {
    /// Creates the error.
    public init() {}

    /// For the user.
    public var description: String {
        // Nobody knows whether they are damaged or macOS just does not open them at the moment.
        "Backfetch cannot read its settings, so nothing is being backed up. The backups you have are not changed. "
            + "Restart the Mac, and if that does not help, set up Backfetch again and choose a new folder for the "
            + "backups.\n\nYour recovery sheet still opens the old ones. If you had several backup locations, add each of them again."
    }
}

/// The destination is not in the list, for example because it was removed a moment ago.
public struct UnknownDestination: Error, Equatable, CustomStringConvertible {
    /// Creates the error.
    public init() {}

    /// For the user.
    public var description: String {
        "This backup location is no longer in the list, so nothing is being backed up there."
    }
}

/// The status cannot be read. The next backup puts it aside.
public struct UnreadableStatus: DetailedError, Equatable {
    /// Why, for programmers.
    public var reason: String
    /// The same.
    public var details: String? { reason }

    /// Creates the error.
    public init(reason: String) { self.reason = reason }

    /// For the user.
    public var description: String {
        "Backfetch cannot read how your last backups went. \(Explanation.noHarm) A new backup solves it."
    }
}

/// The new destination is in the list, but macOS does not start the backups.
public struct HourlyBackupsOff: DetailedError, Equatable {
    /// Why, for the user.
    public var reason: String
    /// The words of macOS about it.
    public var details: String?
    /// Which destination.
    public var destination: UUID

    /// Creates the error.
    public init(reason: String, details: String? = nil, destination: UUID) {
        self.reason = reason
        self.details = details
        self.destination = destination
    }

    /// For the user.
    public var description: String {
        "Everything is set up, but nothing is being backed up there yet. \(reason) Backfetch tries again every hour."
    }
}

/// The backup disk is not connected.
public struct DestinationNotConnected: Error, Equatable, CustomStringConvertible {
    /// Creates the error.
    public init() {}

    /// For the user.
    public var description: String { "The backup disk is not connected. Connect it and try again." }
}

/// Some backups are damaged, so they are missing from the list.
public struct UnreadableBackups: Error, Equatable, CustomStringConvertible {
    /// Those that can be restored, newest first.
    public var others: [Snapshot]

    /// Creates the error.
    public init(others: [Snapshot]) { self.others = others }

    /// For the user.
    public var description: String {
        others.isEmpty
            ? "None of the backups in this location can be read. They may be damaged, or the location is too slow. Try "
                + "again. If that does not help, look in another backup location if you have one."
            : "Some backups in this location cannot be read and are missing from this list. The others can be restored. "
                + "Try again to see whether the missing ones come back."
    }
}
