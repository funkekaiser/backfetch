/// Writes paths so that restic's patterns match exactly them.
public enum ResticPattern {
    /// A pattern that matches this path and nothing else.
    public static func escape(_ path: String) -> String {
        // By scalars, because Swift sees "*" and a following accent as one other character.
        var result = String.UnicodeScalarView()
        for scalar in path.unicodeScalars {
            if special.contains(scalar) { result.append("\\") }
            result.append(scalar)
        }
        return String(result)
    }

    /// A line for `--include-file` or `--exclude-file` that matches this path and nothing else.
    ///
    /// In such a file restic also expands `$`, ends a pattern at a line break, and removes spaces
    /// at the end. `[ ]` is a space that stays.
    public static func fileLine(for path: String) -> String {
        var result = ""
        let scalars = path.unicodeScalars
        for index in scalars.indices {
            let scalar = scalars[index]
            let isLast = scalars.index(after: index) == scalars.endIndex
            if scalar == "\n" {
                // A line break cannot be written, so this says "none of the other characters".
                result += "[^\u{1}-\u{9}\u{B}-\u{10FFFF}]"
            } else if scalar == "$" {
                result += "$$"
            } else if isLast, scalar.properties.isWhitespace {
                result += "[\(scalar)]"
            } else {
                result += escape(String(scalar))
            }
        }
        return result
    }

    /// The path without doubled or trailing slashes, or nil if it is not a plain absolute path.
    public static func cleanAbsolutePath(_ path: String) -> String? {
        let parts = path.unicodeScalars.split(separator: "/").map(String.init)
        guard path.unicodeScalars.first == "/", !path.unicodeScalars.contains("\0"),
            !parts.contains("."), !parts.contains("..")
        else { return nil }
        return "/" + parts.joined(separator: "/")
    }

    private static let special: Set<Unicode.Scalar> = ["\\", "*", "?", "["]
}
