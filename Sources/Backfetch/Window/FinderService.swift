import AppKit
import BackfetchCore

/// "Show Earlier Versions in Backfetch" in the menu that Finder shows for a file or folder. The entry `NSServices`
/// in `Info.plist` names the method here.
@MainActor
final class FinderService: NSObject {
    private let show: (String) -> Void

    /// - Parameter show: gets the full path as Finder has it.
    init(show: @escaping (String) -> Void) { self.show = show }

    /// Returns at once, because Finder waits for it. Any program can call this, with anything on the pasteboard.
    /// If several items are selected, only the first one counts.
    @objc func showEarlierVersions(
        _ pasteboard: NSPasteboard, userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>?
    ) {
        let items = pasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        // A file URL can also have a number instead of the path.
        guard let url = items?.first as? NSURL, let path = url.filePathURL?.path,
            let path = ResticPattern.cleanAbsolutePath(path)
        else {
            error?.pointee = "Choose a file or folder."
            return
        }
        show(path)
    }
}

/// A file or folder that was chosen in Finder.
struct FinderItem: Equatable, Sendable {
    /// The full path as in the backups.
    var path: String
    /// Also for apps and other packages, which Finder shows like files.
    var isFolder: Bool

    /// Creates a value.
    init(path: String, isFolder: Bool) {
        self.path = path
        self.isFolder = isFolder
    }

    /// Finds the path under which restic has saved this. Backups contain a link only as a link, and with iCloud Drive
    /// the same folder can be reached in several ways. Also corrects the spelling to the one on the disk.
    ///
    /// Only looks at names and never opens the item, so nothing is downloaded. An item that is gone counts as a file.
    ///
    /// - Parameters:
    ///   - path: a plain full path.
    ///   - home: the home folder as in the backups.
    init(at path: String, home: String) {
        let folder = (path as NSString).deletingLastPathComponent as NSString
        let name = (path as NSString).lastPathComponent
        var found =
            Self.realPath(path)
            ?? Self.realPath(folder as String).map {
                ($0 as NSString).appendingPathComponent(name)
            } ?? path
        var info = stat()
        isFolder = stat(found, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
        if let realHome = Self.realPath(home), found.isInside(realHome) {
            found =
                home + String(decoding: found.utf8.dropFirst(realHome.utf8.count), as: UTF8.self)
        }
        self.path = found
    }

    private static func realPath(_ path: String) -> String? {
        guard let real = realpath(path, nil) else { return nil }
        defer { free(real) }
        return String(cString: real)
    }
}

extension String {
    /// Whether this path is the folder or something in it. Compares bytes, as restic does.
    func isInside(_ folder: String) -> Bool {
        utf8.elementsEqual(folder.utf8)
            || utf8.starts(with: (folder.hasSuffix("/") ? folder : folder + "/").utf8)
    }
}
