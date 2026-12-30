import ArgumentParser
import BackfetchCore
import BackfetchEngine
import Foundation

/// For the commands that are about all backups: runs `body` for each destination in the list.
///
/// With one, there is no word about it. With more, each gets a heading, and a problem with one does not keep the others
/// from their turn.
func forEachDestination(_ body: (LiveDestination) async throws -> Void) async throws {
    let backend = try Live.backend()
    let destinations = try await listed(in: backend)
    if let only = destinations.first, destinations.count == 1 {
        return try await body(backend.live(only.id))
    }
    var isFailing = false
    for (index, destination) in destinations.enumerated() {
        if index > 0 { print() }
        print(shown(onOneLine(destination.name), home: Live.home))
        do {
            try await body(backend.live(destination.id))
        } catch {
            // Else it could come before the name.
            fflush(stdout)
            fputs("\(shown(Explanation(error).full, home: Live.home))\n", stderr)
            isFailing = true
        }
    }
    if isFailing { throw ExitCode.failure }
}

/// Never empty.
private func listed(in backend: LiveBackend) async throws -> [SavedDestination] {
    guard let settings = try await backend.settings() else { throw NotSetUp() }
    if settings.destinations.isEmpty { throw NoDestination() }
    return settings.destinations
}

/// All have been removed.
private struct NoDestination: Error, CustomStringConvertible {
    var description: String {
        "There is no backup location, so nothing is being backed up. Open Backfetch to add one."
    }
}

/// For the commands that are about the backups in one destination.
struct DestinationOption: ParsableArguments {
    @Option(
        name: .customLong("from"),
        help: "The backup location, by its name in Backfetch. Only needed if there are several.")
    var name: String?

    func destination() async throws -> LiveDestination {
        let backend = try Live.backend()
        return backend.live(try Self.choose(name, from: try await listed(in: backend)).id)
    }

    /// Never guesses: the wrong one could have older files, and nobody would notice.
    static func choose(
        _ name: String?, from destinations: [SavedDestination]
    ) throws -> SavedDestination {
        let names = destinations.map { "  \($0.name)" }.joined(separator: "\n")
        guard let name else {
            guard let only = destinations.first, destinations.count == 1 else {
                throw ValidationError(
                    "There are several backup locations. Choose one with --from:\n\(names)")
            }
            return only
        }
        guard let found = destinations.first(where: { $0.name.lowercased() == name.lowercased() })
        else {
            throw ValidationError("There is no backup location “\(name)”, only:\n\(names)")
        }
        return found
    }
}
