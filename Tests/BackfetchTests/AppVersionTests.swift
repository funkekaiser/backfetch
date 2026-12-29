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

    /// Whoever has an app must find the source of exactly that one.
    @Test func thePagesBelongToTheVersion() {
        let ours = "https://github.com/funkekaiser/backfetch"
        #expect(AppVersion.source(of: "1.2.3")?.absoluteString == "\(ours)/tree/v1.2.3")
        #expect(AppVersion.source(of: nil)?.absoluteString == ours)
        #expect(
            AppVersion.privacyNotice(of: "1.2.3")?.absoluteString
                == "\(ours)/blob/v1.2.3/docs/PRIVACY.md")
        #expect(
            AppVersion.privacyNotice(of: nil)?.absoluteString
                == "\(ours)/blob/main/docs/PRIVACY.md")
    }
}
