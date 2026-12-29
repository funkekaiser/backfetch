import Foundation

/// The version of this app. It only exists in `Info.plist`, where `scripts/build-app.sh` puts it.
enum AppVersion {
    /// Such as "1.2.3". Nil for a development version.
    static let number = number(in: Bundle.main.infoDictionary ?? [:])
    /// For the user.
    static let text = text(for: Bundle.main.infoDictionary ?? [:])

    /// - Parameter info: the contents of `Info.plist`.
    static func number(in info: [String: Any]) -> String? {
        let version = info["CFBundleShortVersionString"] as? String
        return version == "0.0.0" ? nil : version
    }

    /// - Parameter info: the contents of `Info.plist`.
    static func text(for info: [String: Any]) -> String {
        number(in: info).map { "Backfetch \($0)" } ?? "Backfetch, development version"
    }

    // MARK: Pages about this version

    private static let repository = "https://github.com/funkekaiser/backfetch"

    /// The source code. For a development version, the newest there is.
    static func source(of version: String? = number) -> URL? {
        URL(string: version.map { "\(repository)/tree/v\($0)" } ?? repository)
    }

    /// What this version sends and stores.
    static func privacyNotice(of version: String? = number) -> URL? {
        let branch = version.map { "v\($0)" } ?? "main"
        return URL(string: "\(repository)/blob/\(branch)/docs/PRIVACY.md")
    }
}
