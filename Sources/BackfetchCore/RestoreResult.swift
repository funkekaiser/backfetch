import Foundation

/// How a restore ended, if it restored anything at all.
public enum RestoreResult: Equatable, Sendable {
    /// Everything that was asked for is there.
    case complete
    /// Something is missing or may be. `missed` can be empty when restic did not name a file; then
    /// there is a reason.
    case incomplete(missed: [MissedItem], reason: Explanation?)

    /// The name of the new folder until the restore has ended.
    public static func unfinished(_ folder: URL) -> URL {
        named(folder, " (not finished)")
    }

    /// The name of the new folder if something in it is missing or damaged. A damaged file has its right name, size and
    /// date, so without this nobody could tell once the message is gone.
    public static func withGaps(_ folder: URL) -> URL { named(folder, " (incomplete)") }

    /// Where the restored files are, if they were to come into `folder`.
    public func location(for folder: URL) -> URL {
        self == .complete ? folder : Self.withGaps(folder)
    }

    private static func named(_ folder: URL, _ addition: String) -> URL {
        URL(filePath: folder.path + addition, directoryHint: .isDirectory)
    }

    /// Decides the result.
    ///
    /// restic exits with 0 when a requested path is not in the snapshot, and when it left out a file
    /// because there was one already. So "complete" needs more than the exit code.
    ///
    /// - Parameters:
    ///   - lines: everything that `restic restore --json` printed.
    ///   - exitCode: how restic ended.
    ///   - target: the folder restored into. restic puts it before the path when it finds a wrong
    ///     content afterwards, but not in other errors.
    ///   - absent: requested paths that are not in the target folder now.
    public init(lines: [String], exitCode: Int32, target: String, absent: [String]) {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        var missed: [MissedItem] = []
        var missedPaths: Set<String> = []
        var reason: Explanation?
        var skipped: Int?
        for line in lines {
            if case .itemError(let path, let text) = BackupMessage(line: line) {
                guard var path else {
                    reason = Explanation(restic: text, exitCode: exitCode)
                    continue
                }
                if path.hasPrefix(target + "/") { path.removeFirst(target.count) }
                // The first error is the cause, the ones after it are consequences.
                if missedPaths.insert(path).inserted {
                    missed.append(MissedItem(path: path, reason: text))
                }
            } else if let summary = try? decoder.decode(Summary.self, from: Data(line.utf8)),
                summary.messageType == "summary"
            {
                skipped = summary.filesSkipped ?? 0
            }
        }
        for path in absent where missedPaths.insert(path).inserted {
            let text = exitCode == 0 ? "It is not in this backup." : "It was not restored."
            missed.append(MissedItem(path: path, reason: text, isOurs: true))
        }

        if exitCode != 0 {
            reason = Explanation(restic: ResticFailure.reason(in: lines), exitCode: exitCode)
        } else if let skipped, skipped > 0 {
            let files = skipped == 1 ? "1 file was" : "\(skipped) files were"
            reason =
                "\(files) left out, because the new folder already had something with the same name."
        } else if skipped == nil {
            reason = Explanation(
                restic: "restic did not say that it finished", exitCode: exitCode)
        }
        self =
            missed.isEmpty && reason == nil
            ? .complete : .incomplete(missed: missed, reason: reason)
    }

    private static let diskIsGone =
        "The backup disk was disconnected during the restore. Connect it again and repeat the restore."

    /// The same, if the backup disk is no longer connected. restic then only names files that it cannot find.
    public var afterLosingTheDisk: RestoreResult {
        guard case .incomplete(let missed, let reason) = self else { return self }
        return .incomplete(
            missed: missed, reason: Explanation(Self.diskIsGone, details: reason?.details))
    }

    /// What to say to the user if something is missing. Nil if everything is there.
    public var explanation: Explanation? {
        guard case .incomplete(let missed, let reason) = self else { return nil }
        let raw = [reason?.details].compactMap { $0 } + missed.compactMap(\.rawReason)
        let causes = raw.lazy.compactMap { KnownCause(in: $0) }
        // With exFAT or FAT32, a file cannot have a second name (a hard link). Anything else that went wrong is more
        // important.
        let isOnlyLinks =
            !missed.isEmpty && reason?.words != Self.diskIsGone
            && missed.allSatisfy {
                $0.reason.hasPrefix("link ")
                    && $0.reason.hasSuffix(": operation not supported")
            }
        let advice =
            if reason?.words == Self.diskIsGone {
                Self.diskIsGone
            } else if isOnlyLinks {
                "Some files have several names, and the disk with the new folder can only keep one of them. The names "
                    + "listed here are missing, but not what is in these files. To get all names, restore to a folder "
                    + "on this Mac or to a disk formatted for Mac."
            } else if raw.contains(where: FullDisk.isMentioned) {
                "There was not enough space. Free up some, both on this Mac and on the disk with the new folder, or "
                    + "choose a folder on another disk. Then try again."
            } else if causes.contains(.damagedData) {
                "Backfetch could not read a part of your stored backups. They may be damaged. Try the same with another "
                    + "backup."
            } else if let cause = causes.first {
                cause.words.replacingOccurrences(of: Explanation.noHarm + " ", with: "")
            } else if let reason, raw.isEmpty {
                "\(reason.words) Restore what is missing on its own."
            } else if raw.isEmpty {
                "Try the same with another backup."
            } else {
                "Backfetch does not know why. Try again. If the same files are missing then, try another backup."
            }
        // The first few are enough: thousands of files usually have the same problem.
        var details: [String] = []
        for text in raw where details.count < 5 && !details.contains(text) { details.append(text) }
        let warning =
            if raw.isEmpty || isOnlyLinks {
                ""
            } else if missed.isEmpty {
                "Files in it can be damaged or cut off, even if they look right. "
            } else {
                "The files that are named here can be in it too, but damaged or cut off, even if they look right. "
            }
        return Explanation(
            "Not everything could be restored. What worked is in the new folder, and your backups were not changed. "
                + warning + advice, details: details.isEmpty ? nil : details.joined(separator: "\n")
        )
    }

    private struct Summary: Decodable {
        var messageType: String
        // restic leaves it out when it is zero.
        var filesSkipped: Int?
    }
}
