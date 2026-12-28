import Foundation
import Testing

@testable import Backfetch

struct AppVersionTests {
    @Test func aReleaseShowsItsVersion() {
        #expect(AppVersion.text(for: ["CFBundleShortVersionString": "1.2.3"]) == "Backfetch 1.2.3")
    }

    /// Nobody should take a build without a version for a release. So the file in the repository has none.
    @Test func anyOtherBuildSaysSo() throws {
        let file = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../packaging/Info.plist")
        let info = try PropertyListSerialization.propertyList(
            from: Data(contentsOf: file), format: nil)
        #expect(
            AppVersion.text(for: try #require(info as? [String: Any]))
                == "Backfetch, development version")
        #expect(AppVersion.text(for: [:]) == "Backfetch, development version")
    }
}
