import Foundation
import Testing

@testable import BackfetchCore

/// Reads restic output captured in phase 1 from `Fixtures/`.
func messages(fromFixture name: String) throws -> [BackupMessage] {
    let url = try #require(
        Bundle.module.url(forResource: name, withExtension: "jsonl", subdirectory: "Fixtures"))
    return try String(contentsOf: url, encoding: .utf8)
        .split(separator: "\n")
        .map { BackupMessage(line: String($0)) }
}
