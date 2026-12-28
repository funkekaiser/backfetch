import Foundation

/// How a restore ended, if it restored anything at all.
public enum RestoreResult: Equatable, Sendable {
    /// Everything that was asked for is there.
    case complete
    /// Something is missing or may be. `missed` can be empty when restic did not name a file; then
    /// there is a reason.
    case incomplete(missed: [MissedItem], reason: String?)

    /// The name of the new folder until the restore has ended.
    public static func unfinished(_ folder: URL) -> URL {
        URL(filePath: folder.path + " (not finished)", directoryHint: .isDirectory)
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
        var reason: String?
        var skipped: Int?
        for line in lines {
            if case .itemError(let path, let text) = BackupMessage(line: line) {
                guard var path else {
                    reason = text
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
            let text = exitCode == 0 ? "It is not in this snapshot." : "It was not restored."
            missed.append(MissedItem(path: path, reason: text))
        }

        if exitCode != 0 {
            reason = ResticFailure.reason(in: lines) ?? "restic stopped with exit code \(exitCode)"
        } else if let skipped, skipped > 0 {
            reason = "Files left out because the name was already taken: \(skipped)"
        } else if skipped == nil {
            reason = "restic did not say that it finished."
        }
        self =
            missed.isEmpty && reason == nil
            ? .complete : .incomplete(missed: missed, reason: reason)
    }

    private struct Summary: Decodable {
        var messageType: String
        // restic leaves it out when it is zero.
        var filesSkipped: Int?
    }
}
