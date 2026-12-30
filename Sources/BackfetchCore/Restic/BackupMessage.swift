import Foundation

/// One line of output from `restic backup --json -vv`.
///
/// Parsing never fails and never drops a line: anything unknown becomes ``unrecognized(_:)``, so
/// a change in restic's output shows up instead of disappearing.
public enum BackupMessage: Equatable, Sendable {
    /// How far the backup has got.
    case progress(Progress)
    /// restic has finished with a file or folder. The snapshot does not exist yet at this point,
    /// so this does not mean that the file is safely backed up.
    case finished(path: String, change: Change)
    /// Something could not be backed up. restic can report the same path twice. The path is nil
    /// if the line did not say which item it was about.
    case itemError(path: String?, reason: String)
    /// restic's first look, which only counts files, could not read something. That alone is
    /// harmless if the item is still there at the end: the backup itself visits it again and reports its own errors.
    case scanError(path: String?, reason: String)
    /// The backup is done. This is the only message that proves a snapshot exists. The ID is nil if restic made none,
    /// for example in a dry run.
    case summary(snapshotID: String?)
    /// restic is about to exit with an error.
    case exitError(code: Int32, message: String)
    /// Something that we know and do not need, such as a file that is left out because of an exclusion.
    case unimportant
    /// A line that is not one of the above.
    case unrecognized(String)

    /// Counters from a `status` line.
    public struct Progress: Codable, Equatable, Sendable {
        /// Files finished so far.
        public var filesDone: Int
        /// Files found so far. Grows until restic has scanned everything.
        public var totalFiles: Int
        /// Bytes finished so far.
        public var bytesDone: Int64
        /// Bytes found so far.
        public var totalBytes: Int64
        /// Files being read right now.
        public var currentFiles: [String]
    }

    /// How a file or folder compares with the previous snapshot.
    public enum Change: String, Decodable, Sendable {
        /// Not in the previous snapshot.
        case new
        /// In the previous snapshot, but different.
        case modified
        /// Same as in the previous snapshot, and therefore not read.
        case unchanged
    }

    /// Reads one line, without its line break.
    public init(line: String) {
        self = Self.parse(line) ?? .unrecognized(line)
    }
}

extension BackupMessage {
    private struct Header: Decodable {
        var messageType: String
        var action: String?

        private enum CodingKeys: CodingKey { case messageType, action }

        init(from decoder: any Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            messageType = try values.decode(String.self, forKey: .messageType)
            // Whatever else is wrong with an error, it stays one.
            action = try? values.decode(String.self, forKey: .action)
        }
    }

    private struct StatusLine: Decodable {
        // restic leaves out counters that are zero.
        var filesDone: Int?
        var totalFiles: Int?
        var bytesDone: Int64?
        var totalBytes: Int64?
        var currentFiles: [String]?
    }

    private struct FinishedLine: Decodable {
        var action: Change
        var item: String
    }

    private struct ErrorLine: Decodable {
        struct Reason: Decodable {
            var message: String
        }
        var error: Reason
        var item: String?
        var during: String?
    }

    private struct SummaryLine: Decodable {
        var snapshotId: String?
        var dryRun: Bool?
    }

    private struct ExitErrorLine: Decodable {
        var code: Int32
        var message: String
    }

    private static func parse(_ line: String) -> BackupMessage? {
        let data = Data(line.utf8)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func decode<T: Decodable>(_ type: T.Type) -> T? {
            try? decoder.decode(type, from: data)
        }

        guard let header = decode(Header.self) else { return nil }
        switch header.messageType {
        case "status":
            return decode(StatusLine.self).map {
                .progress(
                    Progress(
                        filesDone: $0.filesDone ?? 0,
                        totalFiles: $0.totalFiles ?? 0,
                        bytesDone: $0.bytesDone ?? 0,
                        totalBytes: $0.totalBytes ?? 0,
                        currentFiles: $0.currentFiles ?? []
                    ))
            }
        case "verbose_status":
            if header.action == "scan_finished" { return .unimportant }
            return decode(FinishedLine.self).map { .finished(path: $0.item, change: $0.action) }
        case "error":
            // An error that cannot be read is still an error, so it must not be ignored.
            guard let error = decode(ErrorLine.self) else {
                return .itemError(path: nil, reason: line)
            }
            let path = error.item.flatMap { $0.isEmpty ? nil : $0 }
            return error.during == "scan"
                ? .scanError(path: path, reason: error.error.message)
                : .itemError(path: path, reason: error.error.message)
        case "excluded_item":
            return .unimportant
        case "summary":
            return decode(SummaryLine.self).map {
                .summary(
                    snapshotID: $0.dryRun == true || $0.snapshotId == "" ? nil : $0.snapshotId)
            }
        case "exit_error":
            return decode(ExitErrorLine.self).map {
                .exitError(code: $0.code, message: $0.message)
            }
        default:
            return nil
        }
    }
}
