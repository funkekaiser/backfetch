import BackfetchCore
import Foundation

/// The folder `~/Library`. What of it is backed up depends on what is in it right now, see ``Selection``.
enum Library {
    /// The names of everything in it.
    ///
    /// - Parameters:
    ///   - limit: how many seconds it may take to answer.
    ///   - shouldStop: asked about once a second.
    static func names(
        home: String, system: FileSystem, limit: TimeInterval, shouldStop: () -> String?
    ) throws -> [String] {
        let library = "\(home)/Library"
        // First, because nothing can end the listing below if the folder does not answer.
        try FolderQuestions(home: home, system: system, limit: limit)
            .check(library, shouldStop: shouldStop)
        do {
            return try DownloadPolicy.withoutDownloads {
                try FileManager.default.contentsOfDirectory(atPath: library)
            }
        } catch {
            throw UnreadableLibrary(path: library, reason: error.localizedDescription)
        }
    }
}

/// Without the names in `~/Library`, we do not know what to leave out.
struct UnreadableLibrary: DetailedError {
    var path: String
    var reason: String

    /// For the user.
    var description: String {
        "Nothing can be backed up, because Backfetch cannot look into “\(path)”. \(Explanation.noHarm)"
            + " Allow it in System Settings under Privacy & Security, or restart the Mac."
    }

    var details: String? { reason }
}
