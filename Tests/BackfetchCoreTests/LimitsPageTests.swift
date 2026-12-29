import Foundation
import Testing

@testable import BackfetchCore

struct LimitsPageTests {
    /// What is left out must never be a surprise.
    @Test func listsEveryDefaultExclusion() throws {
        let page = URL(filePath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "docs/limits.md")
        let text = try String(contentsOf: page, encoding: .utf8)
        for entry in DefaultExclusion.all(home: "/h") {
            let path = entry.exclusion.rawValue.dropFirst("/h/".count)
            #expect(text.contains("`\(path)`"), "\(path) is missing in docs/limits.md")
        }
    }
}
