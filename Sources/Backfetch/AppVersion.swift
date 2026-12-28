import Foundation

/// The version of this app. It only exists in `Info.plist`, where `scripts/build-app.sh` puts it.
enum AppVersion {
    /// For the user.
    static let text = text(for: Bundle.main.infoDictionary ?? [:])

    /// - Parameter info: the contents of `Info.plist`.
    static func text(for info: [String: Any]) -> String {
        switch info["CFBundleShortVersionString"] as? String {
        case nil, "0.0.0": "Backfetch, development version"
        case let version?: "Backfetch \(version)"
        }
    }
}
