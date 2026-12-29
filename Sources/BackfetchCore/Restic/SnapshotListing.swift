import Foundation

extension BackedUpItem {
    /// Reads one line of `restic ls --json`. Nil for lines that are not about a file or folder.
    ///
    /// Throws if one that is cannot be read. Left out, it would seem to be missing from the backup.
    public init?(line: String) throws {
        let data = Data(line.utf8)
        guard
            let kind = try? JSONDecoder().decode(Header.self, from: data).messageType,
            kind == "node"
        else { return nil }
        try self.init(JSONDecoder().decode(Node.self, from: data))
    }

    fileprivate init(_ node: Node) throws {
        guard let time = Timestamp(rfc3339: node.mtime) else {
            throw DecodingError.dataCorrupted(
                .init(
                    codingPath: [], debugDescription: "\(node.path) has the date \(node.mtime)"))
        }
        let kind: Kind =
            switch node.type {
            case "file": .file
            case "dir": .folder
            default: .other
            }
        self.init(
            path: node.path, kind: kind, size: kind == .file ? node.size ?? 0 : nil,
            modified: time.date)
    }

    /// Whether it is directly in this folder.
    ///
    /// - Parameter folder: a full path without a slash at the end, except for `/` itself.
    public func isDirectly(in folder: String) -> Bool {
        // By bytes, as in restic. For Swift, both Unicode forms of an umlaut are equal.
        let start = (folder == "/" ? "/" : folder + "/").utf8
        return path.utf8.starts(with: start)
            && !path.utf8.dropFirst(start.count).contains(UInt8(ascii: "/"))
    }

    private struct Header: Decodable {
        var messageType: String
        private enum CodingKeys: String, CodingKey { case messageType = "message_type" }
    }

    fileprivate struct Node: Decodable {
        var path: String
        var type: String
        var size: Int64?
        var mtime: String
    }
}

extension RestoreProgress {
    /// Reads one line of `restic restore --json`. Nil if it does not say how far the restore has got.
    public init?(line: String) {
        guard let status = try? JSONDecoder().decode(Status.self, from: Data(line.utf8)),
            status.messageType == "status"
        else { return nil }
        self.init(
            filesDone: status.filesRestored ?? 0, totalFiles: status.totalFiles ?? 0,
            bytesDone: status.bytesRestored ?? 0, totalBytes: status.totalBytes ?? 0)
    }

    /// How large everything is, from what `restic restore --json --dry-run` printed. Nil if it did not say so.
    public static func totalBytes(ofDryRun lines: [String]) -> Int64? {
        lines.lazy.compactMap { try? JSONDecoder().decode(Status.self, from: Data($0.utf8)) }
            .last { $0.messageType == "summary" }
            .map { $0.totalBytes ?? 0 }
    }

    private struct Status: Decodable {
        var messageType: String
        // restic leaves out counters that are zero.
        var filesRestored: Int?
        var totalFiles: Int?
        var bytesRestored: Int64?
        var totalBytes: Int64?

        private enum CodingKeys: String, CodingKey {
            case messageType = "message_type"
            case filesRestored = "files_restored"
            case totalFiles = "total_files"
            case bytesRestored = "bytes_restored"
            case totalBytes = "total_bytes"
        }
    }
}
