import BackfetchCore
import Foundation
import Observation

/// The list of all versions of one file, in the restore window.
@MainActor @Observable
final class VersionsModel {
    /// What has become of the search.
    enum Search: Equatable {
        case running(SearchProgress?)
        case done(FileVersions)
        case failed(Explanation)
    }

    /// What to say about such a version.
    static let mayBeUnusable =
        "This copy may be unusable, because the file may have been in use during the backup."

    /// Full path.
    let path: String
    private(set) var search: Search
    /// Counts the searches, because the view runs them and ends them when it disappears.
    private(set) var attempt = 1
    /// The ID of a backup. Each version has another one.
    var selected: String?

    @ObservationIgnored private let backups: any StoredBackups
    @ObservationIgnored private let snapshots: [Snapshot]
    @ObservationIgnored private let explain: (any Error) -> Explanation

    /// - Parameters:
    ///   - snapshots: where to search.
    ///   - explain: what to tell the user about an error.
    ///   - search: only for pictures of the window.
    init(
        path: String, backups: any StoredBackups, snapshots: [Snapshot],
        explain: @escaping (any Error) -> Explanation, search: Search = .running(nil)
    ) {
        self.path = path
        self.backups = backups
        self.snapshots = snapshots
        self.explain = explain
        self.search = search
    }

    /// Searches, unless that is done already. Cancelling the task ends it.
    func load() async {
        guard case .running = search else { return }
        do {
            let found = try await backups.versions(of: path, in: snapshots) { progress in
                Task { @MainActor in
                    // The last report can arrive after the end.
                    if case .running = self.search { self.search = .running(progress) }
                }
            }
            search = .done(found)
        } catch {
            if !Task.isCancelled { search = .failed(explain(error)) }
        }
    }

    func tryAgain() {
        search = .running(nil)
        attempt += 1
    }

    /// The version that the user has chosen.
    var version: FileVersion? {
        guard case .done(let found) = search else { return nil }
        return found.versions.first { $0.snapshot.id == selected }
    }
}
