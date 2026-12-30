/// One entry of the list of things that Backfetch always leaves out. `docs/limits.md` and the settings show them.
public struct DefaultExclusion: Sendable {
    /// What is left out.
    public var exclusion: Exclusion
    /// Why, in plain words.
    public var reason: String

    /// The list for one home folder, given as an absolute path.
    ///
    /// Only things that the Mac or an app makes again by itself belong here, plus the Trash, the known gap of
    /// other cloud services and our own SSH key. When in doubt, a folder is backed up.
    public static func all(home: String) -> [DefaultExclusion] {
        let home = home.hasSuffix("/") ? home : home + "/"
        return entries.compactMap { path, reason in
            Exclusion(rawValue: home + path).map { .init(exclusion: $0, reason: reason) }
        }
    }

    private static let cache = "Temporary copies that apps make again when they need them."
    private static let log = "Technical records that apps write for troubleshooting."
    private static let trash = "Files you have already thrown away."

    /// Relative to the home folder. Left out of this list on purpose, although large: iPhone
    /// backups (`Library/Application Support/MobileSync`) and Xcode archives cannot be made again. Neither
    /// can what somebody has put into `.m2/repository` by hand.
    private static let entries: [(path: String, reason: String)] = [
        (".Trash", trash),
        ("\(ICloudFolder.drive)/.Trash", trash),
        ("Library/Caches", cache),
        ("Library/Containers/*/Data/Library/Caches", cache),
        ("Library/Group Containers/*/Library/Caches", cache),
        (".cache", cache),
        ("Library/Containers/*/Data/tmp", "Temporary files of apps, which macOS may delete."),
        ("Library/Logs", log),
        ("Library/Containers/*/Data/Library/Logs", log),
        (
            "Library/CloudStorage",
            "Files from other cloud services such as Dropbox, Google Drive or OneDrive. "
                + "Backfetch cannot back these up yet."
        ),
        (
            "Library/Developer/Xcode/DerivedData",
            "Build results that Xcode makes again from your projects."
        ),
        (
            "Library/Developer/CoreSimulator",
            "Simulated iPhones and other devices for testing apps. Xcode can create new ones."
        ),
        (".npm/_cacache", "Downloads that npm fetches again when it needs them."),
        (".gradle/caches", "Downloads and build results that Gradle makes again."),
        (".yarn/berry/cache", "Downloads that Yarn fetches again when it needs them."),
        (".bun/install/cache", "Downloads that Bun fetches again when it needs them."),
        (".cargo/registry", "Downloads that Cargo fetches again when it needs them."),
        (".nuget/packages", "Downloads that NuGet fetches again when it needs them."),
        (".pub-cache/hosted", "Downloads that Dart and Flutter fetch again when they need them."),
        (".swiftpm/cache", "Downloads that Swift fetches again when it needs them."),
        (".android/cache", "Downloads that the Android tools fetch again when they need them."),
        (
            // A backup and its recovery key must not open the server as well.
            "Library/Application Support/Backfetch/\(Destination.SFTP.keyFile)",
            "The SSH key with which Backfetch logs in to your server. If it is gone, click + under “Backup locations” in "
                + "Settings and connect to the server there. Backfetch then shows a new one, which you have to add to "
                + "the server."
        ),
    ]
}
