import Foundation

/// A file, folder or link in a folder of a snapshot, as `restic cat tree` shows it.
///
/// That format is internal to restic. So anything unexpected in it is an error, and a test compares it with the
/// restic that we use.
public struct TreeEntry: Equatable, Sendable {
    /// What it is. Others, such as sockets, have no contents that a backup could keep.
    public enum Kind: String, Sendable {
        case folder = "dir"
        case file
        case link = "symlink"
    }

    /// An extended attribute, such as the tags of Finder.
    public struct Attribute: Equatable, Sendable {
        /// Its name.
        public var name: String
        /// Its exact value.
        public var value: Data

        /// Creates a value.
        public init(name: String, value: Data) {
            self.name = name
            self.value = value
        }
    }

    /// The exact bytes of the name.
    public var name: Data
    /// What it is.
    public var kind: Kind
    /// Size in bytes, for a file.
    public var size: Int64
    /// When the content last changed.
    public var modified: Date
    /// Whether the owner may run it.
    public var isExecutable: Bool
    /// Where a link points to.
    public var linkTarget: Data
    /// Without the one that macOS gives to every new file.
    public var attributes: [Attribute]

    /// A folder or an ordinary file that is not in the backup itself, but made by us.
    public static func ours(_ kind: Kind, size: Int64 = 0, modified: Date) -> TreeEntry {
        TreeEntry(
            name: Data(), kind: kind, size: size, modified: modified, isExecutable: false,
            linkTarget: Data(), attributes: [])
    }

    /// Reads the output of `restic cat tree`. Throws if anything in it is not as expected: otherwise files could
    /// be missing or look empty without a word.
    public static func list(fromJSON json: String) throws -> [TreeEntry] {
        try JSONDecoder().decode(Tree.self, from: Data(json.utf8)).nodes.compactMap { node in
            guard let kind = Kind(rawValue: node.type) else {
                if ["dev", "chardev", "fifo", "socket"].contains(node.type) { return nil }
                throw UnknownFormat("the type \(node.type)")
            }
            guard let name = unquoted(node.name), !name.isEmpty, name != Data(".".utf8),
                name != Data("..".utf8), !name.contains(0), !name.contains(UInt8(ascii: "/"))
            else { throw UnknownFormat("the name \(node.name)") }
            guard let time = Timestamp.parts(ofRFC3339: node.mtime) else {
                throw UnknownFormat("the date \(node.mtime)")
            }
            // restic leaves out a size of 0.
            let size = node.size ?? 0
            if kind == .file, size < 0 || (size > 0) != (node.content?.isEmpty == false) {
                throw UnknownFormat("the size of \(node.name)")
            }
            let target = node.linktargetRaw ?? node.linktarget.map { Data($0.utf8) }
            if kind == .link, target == nil { throw UnknownFormat("the link \(node.name)") }
            return TreeEntry(
                name: name, kind: kind, size: kind == .file ? size : 0,
                modified: Timestamp.date(time), isExecutable: node.mode & 0o100 != 0,
                linkTarget: target ?? Data(),
                attributes: (node.extendedAttributes ?? [])
                    .filter { $0.name != "com.apple.provenance" }
                    .map { Attribute(name: $0.name, value: $0.value ?? Data()) })
        }
    }

    /// Undoes the quoting of Go, in which restic stores names: a line break is the text `\n`, and a byte that is no
    /// text is `\xff`. Nil if it is no such text.
    static func unquoted(_ text: String) -> Data? {
        let simple: [UInt8: UInt8] = [
            UInt8(ascii: "a"): 7, UInt8(ascii: "b"): 8, UInt8(ascii: "f"): 12,
            UInt8(ascii: "n"): 10, UInt8(ascii: "r"): 13, UInt8(ascii: "t"): 9,
            UInt8(ascii: "v"): 11, UInt8(ascii: "\\"): UInt8(ascii: "\\"),
            UInt8(ascii: "\""): UInt8(ascii: "\""),
        ]
        let digits: [UInt8: Int] = [
            UInt8(ascii: "x"): 2, UInt8(ascii: "u"): 4, UInt8(ascii: "U"): 8,
        ]
        var result = Data()
        var rest = Array(text.utf8)[...]
        while let byte = rest.popFirst() {
            guard byte == UInt8(ascii: "\\") else {
                result.append(byte)
                continue
            }
            guard let letter = rest.popFirst() else { return nil }
            if let byte = simple[letter] {
                result.append(byte)
                continue
            }
            guard let count = digits[letter], rest.count >= count,
                let number = UInt32(String(decoding: rest.prefix(count), as: UTF8.self), radix: 16)
            else { return nil }
            rest = rest.dropFirst(count)
            if letter == UInt8(ascii: "x") {
                result.append(UInt8(number))
            } else {
                guard let scalar = Unicode.Scalar(number) else { return nil }
                result.append(contentsOf: String(Character(scalar)).utf8)
            }
        }
        return result
    }

    private struct UnknownFormat: Error, CustomStringConvertible {
        var description: String
        init(_ what: String) { description = "unknown format: \(what)" }
    }

    private struct Tree: Decodable { var nodes: [Node] }

    private struct Node: Decodable {
        var name: String
        var type: String
        var mode: UInt32
        var mtime: String
        var size: Int64?
        var content: [String]?
        var linktarget: String?
        // Only if the target is no valid text.
        var linktargetRaw: Data?
        var extendedAttributes: [Attribute]?

        struct Attribute: Decodable {
            var name: String
            var value: Data?
        }

        private enum CodingKeys: String, CodingKey {
            case name, type, mode, mtime, size, content, linktarget
            case linktargetRaw = "linktarget_raw"
            case extendedAttributes = "extended_attributes"
        }
    }
}
