import BackfetchCore
import Foundation

/// Removes the local copies that a backup had to download, so that it does not fill the disk.
public struct Eviction: Sendable {
    /// What happened to one file.
    public enum Outcome: Equatable, Sendable {
        /// The content is only in iCloud again.
        case evicted
        /// Nothing was done, on purpose.
        case skipped(EvictionSkipReason)
        /// The file may still take up space. Its content is not at risk.
        case failed(reason: String)
    }

    var system = FileSystem.real
    /// Asks macOS to remove the local copy.
    var evict: @Sendable (URL) throws -> Void = {
        try FileManager.default.evictUbiquitousItem(at: $0)
    }

    /// Creates the real thing.
    public init() {}

    /// Evicts one file, if it is still as it was when it was recorded.
    ///
    /// Call this once restic has reported the file as finished, because restic never returns to it.
    /// Blocks the calling thread.
    ///
    /// - Parameter file: from an ``ICloudScan`` that was made before the backup.
    public func run(_ file: ICloudFile) -> Outcome {
        do {
            if let reason = file.reasonToKeep(now: try state(of: file.path)) {
                return .skipped(reason)
            }
            try evict(URL(filePath: file.path, directoryHint: .notDirectory))
            guard let after = try state(of: file.path) else { return .skipped(.deleted) }
            // macOS can report success although the content is still here.
            return after.isICloudOnly
                ? .evicted : .failed(reason: "macOS did not remove the local copy.")
        } catch let error as POSIXFailure {
            return .failed(reason: error.description)
        } catch {
            return .failed(reason: error.localizedDescription)
        }
    }

    /// Nil if there is no such file.
    private func state(of path: String) throws -> FileState? {
        try DownloadPolicy.withoutDownloads {
            var info = stat()
            if lstat(path, &info) == 0 { return system.state(info) }
            if errno == ENOENT || errno == ENOTDIR { return nil }
            throw POSIXFailure("lstat")
        }
    }
}
