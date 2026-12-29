import Foundation

/// Makes the contents of a file named `._<name>`. In such a file, macOS looks for the tags, the icon and the other
/// extended attributes of the file or folder `<name>`, on every volume that cannot store them itself (AppleDouble).
public enum AttributeFile {
    /// The contents for these attributes. All numbers are big-endian.
    public static func contents(of attributes: [TreeEntry.Attribute]) -> Data {
        var finderInfo = Data(count: 32)
        var resourceFork = Data()
        var others: [(name: Data, value: Data)] = []
        for attribute in attributes {
            if attribute.name == "com.apple.FinderInfo", attribute.value.count == 32 {
                finderInfo = Data(attribute.value)
            } else if attribute.name == "com.apple.ResourceFork" {
                resourceFork = attribute.value
            } else {
                others.append((Data(attribute.name.utf8) + [0], attribute.value))
            }
        }
        // Programs can set a tag without its colour, but on a volume like ours, Finder draws only the colour.
        if finderInfo[9] & 0x0E == 0, let colour = colour(in: attributes) {
            finderInfo[9] |= colour << 1
        }

        // The entry for an attribute has 11 bytes and its name, filled up to a multiple of 4.
        func size(_ name: Data) -> Int { (11 + name.count + 3) & ~3 }
        let valuesStart = 120 + others.reduce(0) { $0 + size($1.name) }
        var entries = Data()
        var values = Data()
        for (name, value) in others {
            var entry = number(valuesStart + values.count) + number(value.count) + [0, 0]
            entry.append(UInt8(truncatingIfNeeded: name.count))
            entry.append(name)
            entries += entry + Data(count: size(name) - entry.count)
            values += value
        }
        let end = valuesStart + values.count

        var result = number(0x0005_1607) + number(0x0002_0000)
        result += Data("Mac OS X        ".utf8) + [0, 2]
        // Two parts: the Finder info together with all other attributes, and the resource fork.
        for value in [9, 50, end - 50, 2, end, resourceFork.count] { result += number(value) }
        result += finderInfo + [0, 0] + Data("ATTR".utf8)
        for value in [0, end, valuesStart, values.count, 0, 0, 0] { result += number(value) }
        result += [0, 0, UInt8(others.count >> 8 & 0xFF), UInt8(others.count & 0xFF)]
        return result + entries + values + resourceFork
    }

    /// The colour of the last tag that has one, from 1 to 7, as Finder chooses it.
    private static func colour(in attributes: [TreeEntry.Attribute]) -> UInt8? {
        let tags = attributes.first { $0.name == "com.apple.metadata:_kMDItemUserTags" }
        guard let tags,
            let list = try? PropertyListSerialization.propertyList(from: tags.value, format: nil),
            let texts = list as? [String]
        else { return nil }
        // Each is a name, a line break and the number of the colour.
        return texts.compactMap { text in
            text.split(separator: "\n").dropFirst().last.flatMap { UInt8($0) }
        }
        .last { (1...7).contains($0) }
    }

    private static func number(_ value: Int) -> Data {
        withUnsafeBytes(of: UInt32(truncatingIfNeeded: value).bigEndian) { Data($0) }
    }
}
