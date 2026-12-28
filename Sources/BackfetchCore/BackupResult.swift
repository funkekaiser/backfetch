/// How a backup ended. There are only these three results.
public enum BackupResult: Equatable, Sendable {
    /// Everything is in the snapshot, except for `vanished`: files that were no longer in their
    /// place when restic wanted to read them. They were deleted, or moved, and then the next backup
    /// finds them in their new place.
    case complete(snapshotID: String, vanished: [String] = [])
    /// There is a snapshot, but something is missing from it or may be. `missed` can be empty
    /// when restic reported a problem without naming a file.
    case incomplete(snapshotID: String, missed: [MissedItem])
    /// There is no usable snapshot.
    case failed(reason: String)

    /// The result if restic did all it was told to, but these files are not backed up properly.
    public func withGaps(_ items: [MissedItem]) -> BackupResult {
        switch self {
        case _ where items.isEmpty: self
        case .complete(let id, _): .incomplete(snapshotID: id, missed: items)
        case .incomplete(let id, let missed): .incomplete(snapshotID: id, missed: missed + items)
        case .failed: self
        }
    }

    /// Mentions more files that were deleted or moved while the backup ran.
    public func withVanished(_ paths: [String]) -> BackupResult {
        guard case .complete(let id, let vanished) = self else { return self }
        return .complete(snapshotID: id, vanished: Set(vanished + paths).sorted())
    }
}

/// A file or folder that is not backed up properly. Usually it is missing from the snapshot.
public struct MissedItem: Equatable, Hashable, Codable, Sendable {
    /// Full path. For a folder, everything inside it is missing too.
    public var path: String
    /// What was wrong, in restic's words or ours.
    public var reason: String
    /// Whether there is a copy in the snapshot, but it may be unusable or lack something.
    public var hasDoubtfulCopy: Bool

    /// Creates a missed item.
    public init(path: String, reason: String, hasDoubtfulCopy: Bool = false) {
        self.path = path
        self.reason = reason
        self.hasDoubtfulCopy = hasDoubtfulCopy
    }

    /// The ``reason`` for the user, with what to do about the most common ones.
    public var explanation: String {
        let reason = reason.lowercased()
        // macOS answers with the first if the user has not allowed it, and with the second if the file belongs
        // to somebody else.
        if reason.hasSuffix("operation not permitted") {
            return
                "macOS does not let Backfetch open this. Allow it in System Settings under Privacy & "
                + "Security."
        }
        if reason.hasSuffix("permission denied") {
            return
                "Your user account may not open this. You can change that in Finder, with Get Info under "
                + "Sharing & Permissions."
        }
        return self.reason
    }
}

/// Collects restic's messages during a backup and decides the result.
public struct BackupReport: Sendable {
    private var missed: [MissedItem] = []
    private var missedPaths: Set<String> = []
    private var snapshotID: String?
    private var exitMessage: String?
    private var hasUnnamedError = false
    /// restic wrote something that could be about a file.
    private var hasUnclearOutput = false
    private var isSourceAbsent = false
    private var unseenSources: [String]
    private let sources: Set<String>

    /// Whether restic could not load a part of the parent snapshot. Only a check can tell whether the
    /// repository is damaged.
    public private(set) var suggestsDamage = false
    /// Lines that restic wrote and we did not understand. Only the first ones.
    public private(set) var unrecognized: [String] = []
    private static let unrecognizedLimit = 50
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
        switch message {
        case .itemError(let path, let reason):
            if reason.contains("the repository could be damaged") { suggestsDamage = true }
            guard let path else {
                hasUnnamedError = true
                return
            }
            if missedPaths.insert(path).inserted {
                // Said about an unchanged file that is in the snapshot, but for example without its tags.
                let hasCopy = reason.hasPrefix("incomplete metadata")
                missed.append(MissedItem(path: path, reason: reason, hasDoubtfulCopy: hasCopy))
            }
        case .finished(let path, _):
            let path = Self.withoutTrailingSlash(path)
            unseenSources.removeAll { $0 == path }
        case .summary(let summary):
            snapshotID = summary.snapshotID
        case .exitError(_, let message):
            exitMessage = message
        case .unrecognized(let line):
            if sources.contains(where: { line == "\($0) does not exist, skipping" }) {
                // Known already, because the source is never reported as finished.
                isSourceAbsent = true
                return
            }
            if !ResticFailure.isAboutDestination(line) { hasUnclearOutput = true }
            if unrecognized.count < Self.unrecognizedLimit { unrecognized.append(line) }
        case .progress, .scanFinished, .scanError, .excluded:
            break
        }
    }

    /// The result, once restic has exited.
    ///
    /// "Complete" needs all of these: exit code 0, a snapshot, no errors, and every source seen.
    /// The one exception: exit code 3 is fine if every item restic complained about is gone now, and
    /// if we understood everything it said. Otherwise a line could be about another file.
    ///
    /// - Parameter vanished: those of ``pathsToCheck`` that no longer exist. If a source itself is
    ///   among them, for example an unplugged disk, nothing is excused.
    public func result(exitCode: Int32, vanished: Set<String> = []) -> BackupResult {
        guard let snapshotID, exitCode == 0 || exitCode == 3 else {
            return .failed(reason: exitMessage ?? "restic stopped with exit code \(exitCode)")
        }
        let gone =
            unseenSources
            .filter { !missedPaths.contains($0) }
            .map { MissedItem(path: $0, reason: Self.absentSource) }
        let canExcuse = vanished.isDisjoint(with: sources) && !hasUnclearOutput
        let excused = canExcuse ? missedPaths.intersection(vanished) : []
        let missing = missed.filter { !excused.contains($0.path) } + gone
        let exitCodeIsExplained = exitCode == 0 || !excused.isEmpty
        guard exitCodeIsExplained, missing.isEmpty, !hasUnnamedError else {
            return .incomplete(snapshotID: snapshotID, missed: missing)
        }
        return .complete(snapshotID: snapshotID, vanished: excused.sorted())
    }

    /// Whether the result names everything that may be missing.
    public func namesEveryGap(exitCode: Int32) -> Bool {
        // With 3, restic says that it could not read something.
        !hasUnnamedError && !hasUnclearOutput
            && (exitCode == 0 || !missed.isEmpty || isSourceAbsent)
    }

    /// Check after the backup which of these still exist, and pass the others to
    /// ``result(exitCode:vanished:)``.
    public var pathsToCheck: Set<String> { missedPaths.union(sources) }

    private static func withoutTrailingSlash(_ path: String) -> String {
        path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
    }
}
