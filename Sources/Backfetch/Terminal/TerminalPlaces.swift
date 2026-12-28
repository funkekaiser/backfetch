import ArgumentParser
import BackfetchCore
import BackfetchEngine
import Foundation

/// For the commands that are about all backups: runs `body` for each place that is set up.
///
/// With one place, there is no word about places. With two, each gets a heading, and a problem with one does not keep
/// the other from its turn.
func forEachPlace(_ body: (LiveBackend) async throws -> Void) async throws {
    let first = try Live.backend()
    let second = try Live.backend(for: .second)
    guard await second.isSetUp else { return try await body(first) }
    var isFailing = false
    for backend in [first, second] {
        if backend.place == .second { print() }
        let name = (try? await backend.settings()).map { ": \($0.shownPlace)" } ?? ""
        print((backend.place == .first ? "First place" : "Second place") + name)
        do {
            try await body(backend)
        } catch {
            print(shown("\(error)", home: Live.home))
            isFailing = true
        }
    }
    if isFailing { throw ExitCode.failure }
}

extension LiveBackend {
    /// Also if the settings cannot be read, because that must be said.
    fileprivate var isSetUp: Bool {
        get async {
            do { return try await settings() != nil } catch { return true }
        }
    }
}

/// For the commands that are about the backups in one place.
struct PlaceOption: ParsableArguments {
    @Flag(name: .customLong("second"), help: "Use the backups in the second place.")
    var isSecond = false

    func backend() async throws -> LiveBackend {
        let backend = try Live.backend(for: isSecond ? .second : .first)
        if isSecond, await !backend.isSetUp {
            throw ValidationError("There is no second place for the backups.")
        }
        return backend
    }
}
