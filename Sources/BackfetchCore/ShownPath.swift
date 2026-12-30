import Foundation

/// A path as people know it: "iCloud Drive/Film.mov" or "~/Documents/a.txt". Also takes a whole message with
/// paths in it. Only for showing: what is saved, or given to restic, keeps the full path.
///
/// Control characters except line breaks and tabs become "\u{FFFD}". Terminal would obey them, and names of files and
/// answers of servers can contain them.
///
/// - Parameter home: the full path of the home folder that the paths are from.
public func shown(_ text: String, home: String) -> String {
    var text = text
    // iCloud Drive is in the home folder, so it comes first. Folders of other apps in iCloud have only their
    // technical name, and stay as they are.
    for (folder, name) in [
        ("\(home)/Library/Mobile Documents/com~apple~CloudDocs", "iCloud Drive"), (home, "~"),
    ] {
        var result = ""
        var rest = text[...]
        while let found = rest.firstRange(of: folder) {
            let before =
                found.lowerBound == text.startIndex
                ? nil : text[text.index(before: found.lowerBound)]
            let after = rest[found.upperBound...].first
            // Not in the middle of another path, and not "/Users/annabel" for "/Users/anna".
            let isWhole =
                (before.map { " \n“\"'(".contains($0) } ?? true)
                && (after.map { "/”\"':".contains($0) } ?? true)
            result += rest[..<found.lowerBound] + (isWhole ? name : folder)
            rest = rest[found.upperBound...]
        }
        text = result + rest
    }
    return String(
        String.UnicodeScalarView(
            text.unicodeScalars.map {
                $0.properties.generalCategory == .control && $0 != "\n" && $0 != "\t"
                    ? "\u{FFFD}" : $0
            }))
}

/// A path or a name without line breaks, which become "\u{FFFD}". In a list or a message, a line break in the name of a
/// file could look like a line of ours. Only for showing, and before ``shown(_:home:)``, which leaves them.
public func onOneLine(_ name: String) -> String {
    name.components(separatedBy: .newlines).joined(separator: "\u{FFFD}")
}
