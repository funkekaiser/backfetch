/// Where macOS keeps the files of iCloud, relative to the home folder.
public enum ICloudFolder {
    /// The name of ``all`` in `~/Library`.
    public static let name = "Mobile Documents"
    /// iCloud Drive, and next to it the iCloud folders of apps.
    public static let all = "Library/\(name)"
    /// iCloud Drive.
    public static let drive = "\(all)/com~apple~CloudDocs"
}

extension String {
    /// Whether this path is the folder or something in it. Compares bytes, as restic does.
    public func isInside(_ folder: String) -> Bool {
        utf8.elementsEqual(folder.utf8)
            || utf8.starts(with: (folder.hasSuffix("/") ? folder : folder + "/").utf8)
    }
}
