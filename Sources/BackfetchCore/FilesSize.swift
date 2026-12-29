/// How many bytes the files take up that would be backed up, and the folders that are most of it.
public struct FilesSize: Equatable, Sendable {
    /// One folder with everything in it that would be backed up.
    public struct Folder: Equatable, Sendable {
        /// The full path.
        public var path: String
        /// How much its files take up.
        public var bytes: Int64

        /// Creates a value.
        public init(path: String, bytes: Int64) {
            self.path = path
            self.bytes = bytes
        }
    }

    /// What was measured.
    public private(set) var selection: Selection
    /// All files together. Those that are only in iCloud count with their full size.
    public private(set) var bytes: Int64
    /// The largest first. None is inside another one, and each can be left out.
    public private(set) var folders: [Folder]
    /// What could not be looked at, at least in part. So it can be more than ``bytes``.
    public private(set) var unmeasured: [String]

    /// Creates a value.
    public init(
        selection: Selection, bytes: Int64, folders: [Folder] = [], unmeasured: [String] = []
    ) {
        self.selection = selection
        self.bytes = bytes
        self.folders = folders.sorted { ($1.bytes, $0.path) < ($0.bytes, $1.path) }
        self.unmeasured = unmeasured
    }

    /// The folders whose subfolders are counted one by one. The one around them is too much to leave out, or cannot
    /// be: `~/Library` contains iCloud Drive.
    public static func foldersToSplit(home: String) -> [String] {
        [
            "", "/Library", "/Library/Mobile Documents",
            "/Library/Mobile Documents/com~apple~CloudDocs",
        ]
        .map { home + $0 }
    }

    /// The same after more of ``folders`` were left out, or nil if that has to be measured again.
    public func applying(_ new: Selection) -> FilesSize? {
        guard new.scope == selection.scope, selection.leftOut.allSatisfy(new.leftOut.contains)
        else { return nil }
        var result = self
        for path in new.leftOut where !selection.leftOut.contains(path) {
            guard
                let index = result.folders.firstIndex(where: {
                    // As exact as an exclusion.
                    $0.path.utf8.elementsEqual(path.utf8)
                })
            else {
                return nil
            }
            result.bytes -= result.folders.remove(at: index).bytes
            result.unmeasured.removeAll { Exclusion(rawValue: path)?.matches($0) == true }
        }
        result.selection = new
        return result
    }
}
