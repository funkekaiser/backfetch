import Foundation
import Testing

@testable import BackfetchCore

struct ReadmeTests {
    /// What is left out must never be a surprise.
    @Test func listsEveryDefaultExclusion() throws {
        let readme = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "README.md")
        let text = try String(contentsOf: readme, encoding: .utf8)
        for entry in DefaultExclusion.all(home: "/h") {
            let path = entry.exclusion.rawValue.dropFirst("/h/".count)
            #expect(text.contains("`\(path)`"), "\(path) is missing in the README")
        }
    }
}
