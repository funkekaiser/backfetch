import Foundation

/// The work of others in this app, and all licences. `scripts/licences.py` collects them.
struct Credits {
    /// Something that is in this app.
    struct Credit: Decodable, Equatable {
        enum Kind: String, Decodable {
            case program, libraries, package, font
        }

        var kind: Kind
        var name: String
        var version: String?
        var link: URL
        /// The name of the file with its licence.
        var file: String

        /// What it is, for the user.
        var detail: String {
            switch kind {
            case .program: "Stores and encrypts your backups. Version \(version ?? "unknown")."
            case .libraries: "Everything that restic itself is built with."
            case .package: "Swift package, version \(version ?? "unknown")."
            case .font: "Font."
            }
        }
    }

    struct Missing: Error, CustomStringConvertible {
        var description: String {
            "The licences are missing in this copy of Backfetch. Please download it again."
        }
    }

    /// The file with the licence of Backfetch itself.
    static let ownLicence = "Backfetch.txt"

    /// Never empty.
    var others: [Credit]
    private var folder: URL

    /// - Parameter folder: contains `credits.json` and the licences.
    static func load(from folder: URL? = folder) throws -> Credits {
        guard let folder, let list = try? Data(contentsOf: folder.appending(path: "credits.json")),
            let others = try? JSONDecoder().decode([Credit].self, from: list), !others.isEmpty
        else { throw Missing() }
        return Credits(others: others, folder: folder)
    }

    func text(of file: String) throws -> String {
        var url = folder.appending(path: file)
        #if DEBUG
            if file == Self.ownLicence { url = Self.repository.appending(path: "LICENSE") }
        #endif
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { throw Missing() }
        return text
    }

    #if DEBUG
        // Development builds and tests are no app bundle.
        private static let repository = URL(filePath: #filePath)
            .appending(path: "../../../../..").standardized
        private static let folder: URL? = repository.appending(path: "packaging/licences")
        private static var info: NSDictionary? {
            NSDictionary(contentsOf: repository.appending(path: "packaging/Info.plist"))
        }
    #else
        private static let folder = Bundle.main.resourceURL?.appending(path: "Licences")
        private static var info: [String: Any]? { Bundle.main.infoDictionary }
    #endif

    /// Whose work Backfetch is and what may be done with it. macOS shows the same in Finder.
    static let notice = info?["NSHumanReadableCopyright"] as? String ?? ""
}
