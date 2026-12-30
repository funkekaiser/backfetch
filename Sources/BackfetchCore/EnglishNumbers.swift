import Foundation

// Always written the English way, like the words around them, and not as this Mac is set.

private let english = Locale(identifier: "en_US")

extension BinaryInteger {
    /// Such as "12,345", for the user.
    public var inEnglish: String {
        Int64(clamping: self).formatted(.number.locale(english))
    }

    /// This number of bytes, such as "1.5 GB", for the user.
    ///
    /// - Parameter spellsOutZero: whether nothing is "Zero kB" instead of "0 bytes".
    public func bytesInEnglish(spellsOutZero: Bool = true) -> String {
        Int64(clamping: self)
            .formatted(.byteCount(style: .file, spellsOutZero: spellsOutZero).locale(english))
    }
}
