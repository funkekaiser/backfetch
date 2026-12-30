/// How a backup ended. There are only these three results.
public enum BackupResult: Equatable, Sendable {
    /// Everything is in the snapshot, except for `vanished`: files that were no longer in their
    /// place when restic wanted to read them. They were deleted, or moved, and then the next backup
    /// finds them in their new place.
    case complete(snapshotID: String, vanished: [String] = [])
    /// There is a snapshot, but something is missing from it or may be. `missed` can be empty
    /// when restic reported a problem without naming a file.
    case incomplete(snapshotID: String, missed: [MissedItem])
    /// There is no usable snapshot. For the reason and the details see ``Explanation``.
    case failed(reason: String, details: String? = nil)

    /// The result if restic did all it was told to, but these files are not backed up properly.
    public func withGaps(_ items: [MissedItem]) -> BackupResult {
        switch self {
        case _ where items.isEmpty: self
        case .complete(let id, _): .incomplete(snapshotID: id, missed: items)
        case .incomplete(let id, let missed): .incomplete(snapshotID: id, missed: missed + items)
        case .failed: self
        }
    }
}

/// A file or folder that is not backed up properly. Usually it is missing from the snapshot.
public struct MissedItem: Equatable, Hashable, Codable, Sendable {
    /// Full path. For a folder, everything inside it is missing too.
    public var path: String
    /// What was wrong, in restic's words or ours.
    public var reason: String

    /// Whether the ``reason`` is ours and for the user. Nil if it is one of restic or macOS, and in a status from an
    /// older version.
    private var isOurs: Bool?

    /// Creates a missed item.
    ///
    /// - Parameter isOurs: whether the reason is a text for the user, and not one of restic or macOS.
    public init(path: String, reason: String, isOurs: Bool = false) {
        self.path = path
        self.reason = reason
        self.isOurs = isOurs ? true : nil
    }

    /// The ``reason`` for the user, with what to do about it.
    public var explanation: String { known ?? Self.unknown }

    /// The words of restic or macOS, if the ``explanation`` cannot say what they mean.
    public var details: String? { known == nil ? reason : nil }

    /// The ``reason`` if it is one of restic or macOS.
    var rawReason: String? { isOurs == true ? nil : reason }

    /// The ``reason`` for the user if it is about a restore. The words of restic are in ``RestoreResult/explanation``.
    public var restoreExplanation: String {
        isOurs == true ? reason : "It was not restored properly."
    }

    private static let unknown =
        "Backfetch could not read this and does not know why. Try to open it in Finder. If that works, the next backup "
        + "usually gets it. If it is only in iCloud, check that this Mac is online."

    private var known: String? {
        if isOurs == true { return reason }
        let words = reason.lowercased()
        // macOS answers with the first if the user has not allowed it, and with the second if the file belongs
        // to somebody else.
        if words.hasSuffix("operation not permitted") {
            return
                "macOS does not let Backfetch open this. Allow it in System Settings under Privacy & "
                + "Security."
        }
        if words.hasSuffix("permission denied") {
            return
                "Your user account may not open this. You can change that in Finder, with Get Info under "
                + "Sharing & Permissions."
        }
        return nil
    }
}

/// Collects restic's messages during a backup and decides the result.
public struct BackupReport: Sendable {
    private var missed: [MissedItem] = []
    private var missedPaths: Set<String> = []
    /// Paths with an error that does not say that they are absent. They are never excused: a folder that was
    /// refused can have been renamed since.
    private var unreadPaths: Set<String> = []
    /// What restic could not read when it only counted files.
    private var unreadWhileCounting: [MissedItem] = []
    private var snapshotID: String?
    /// Why it failed, if it did.
    private var reason = ResticFailure.Reason()
    private var hasUnnamedError = false
    private var unseenSources: [String]
    private let sources: Set<String>

    /// Whether restic wrote something that could be about a file.
    public private(set) var hasUnclearOutput = false

    /// Whether restic could not load a part of the parent snapshot. Only a check can tell whether the
    /// repository is damaged.
    public private(set) var suggestsDamage = false
    private static let absentSource =
        "It was not there during the backup, or it is only a link to another folder."

    /// Creates an empty report.
    ///
    /// - Parameter sources: the absolute paths given to restic. restic says nothing if one of them
    ///   disappears during the backup, so every one has to be reported as finished.
    public init(sources: [String]) {
        unseenSources = sources.map(Self.withoutTrailingSlash)
        self.sources = Set(unseenSources)
    }

    /// Takes note of one message. Order does not matter.
    public mutating func record(_ message: BackupMessage) {
        reason.record(message)
        switch message {
        case .itemError(let path, let reason):
            if reason.contains("the repository could be damaged") { suggestsDamage = true }
            guard let path else {
                hasUnnamedError = true
                return
            }
            if !Self.isAbsent(path, in: reason) { unreadPaths.insert(path) }
            if missedPaths.insert(path).inserted {
                missed.append(MissedItem(path: path, reason: reason))
            }
        case .finished(let path, _):
            let path = Self.withoutTrailingSlash(path)
            unseenSources.removeAll { $0 == path }
        case .summary(let summary):
            snapshotID = summary.snapshotID
        case .unrecognized(let line):
            // Known already, because the source is never reported as finished.
            if sources.contains(where: { line == "\($0) does not exist, skipping" }) { return }
            // After our own stop.
            if line == "\rsignal interrupt received, cleaning up " { return }
            if !ResticFailure.isAboutDestination(line) { hasUnclearOutput = true }
        case .scanError(let path?, let reason):
            if !Self.isAbsent(path, in: reason), unreadPaths.insert(path).inserted {
                unreadWhileCounting.append(MissedItem(path: path, reason: reason))
            }
        case .progress, .scanFinished, .scanError, .excluded, .exitError:
            break
        }
    }

    /// The result, once restic has exited.
    ///
    /// "Complete" needs all of these: exit code 0, a snapshot, no errors, and every source seen.
    /// The one exception: exit code 3 is fine if every item restic complained about was absent when it
    /// wanted to read it and is gone now, and if we understood everything it said. Otherwise a line could
    /// be about another file.
    ///
    /// What restic could not read while it only counted files is missing if it is gone now: restic says nothing
    /// about what it no longer finds in the backup itself.
    ///
    /// - Parameter vanished: those of ``pathsToCheck`` that no longer exist. If a source itself is
    ///   among them, for example an unplugged disk, nothing is excused.
    public func result(exitCode: Int32, vanished: Set<String> = []) -> BackupResult {
        guard let snapshotID, exitCode == 0 || exitCode == 3 else {
            let why = Explanation(restic: reason.text, exitCode: exitCode)
            return .failed(reason: why.words, details: why.details)
        }
        let reported =
            missed
            + unreadWhileCounting.filter {
                vanished.contains($0.path) && !missedPaths.contains($0.path)
            }
        let gone =
            unseenSources
            .filter { source in !reported.contains { $0.path == source } }
            .map { MissedItem(path: $0, reason: Self.absentSource, isOurs: true) }
        let canExcuse = vanished.isDisjoint(with: sources) && !hasUnclearOutput
        let excused = canExcuse ? missedPaths.intersection(vanished).subtracting(unreadPaths) : []
        let missing = reported.filter { !excused.contains($0.path) } + gone
        let exitCodeIsExplained = exitCode == 0 || !excused.isEmpty
        guard exitCodeIsExplained, missing.isEmpty, !hasUnnamedError else {
            return .incomplete(snapshotID: snapshotID, missed: missing)
        }
        return .complete(snapshotID: snapshotID, vanished: excused.sorted())
    }

    /// Check after the backup which of these still exist, and pass the others to
    /// ``result(exitCode:vanished:)``.
    public var pathsToCheck: Set<String> {
        missedPaths.union(sources).union(unreadWhileCounting.map(\.path))
    }

    /// Whether restic says that this very path does not exist. The same words after another path can be about
    /// a file in the repository.
    private static func isAbsent(_ path: String, in reason: String) -> Bool {
        reason.hasSuffix(" \(path): no such file or directory")
    }

    private static func withoutTrailingSlash(_ path: String) -> String {
        path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}
