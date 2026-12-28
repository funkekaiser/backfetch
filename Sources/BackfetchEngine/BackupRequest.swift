import Foundation

/// "Back up now": a small file for the background job, which otherwise only backs up when it is time.
public enum BackupRequest {
    static let file = "backup-requested"

    /// Leaves a request.
    static func make(in store: JSONStore) throws { try store.write(Date.now, to: file) }

    /// Removes the request and returns whether there was one. The job does this at its start, so that a request
    /// that comes later is not lost.
    public static func take(from store: JSONStore) throws -> Bool {
        if unlink(store.folder.appending(path: file).path) == 0 { return true }
        guard errno == ENOENT else { throw POSIXFailure("unlink") }
        return false
    }
}
